#!/usr/bin/env python3
"""Cluster seam, policy half: reads the rendered manifests (YAML on stdin) and
checks what the Management Cluster would enforce on them. The Management
Cluster runs no Kyverno, so that is Pod Security admission: it asserts the Pod
Security `restricted` fields (Kubernetes 1.31 profile) and the tickets'
behaviours.

The input is the Namespace and Site Config (`kubectl kustomize
manifests/devcontainer`) followed by what the ResourceSet generates for a
Roster (`flux-operator build resourceset`). The Roster file names who must be
there, and everything per admin is checked for every admin in it:

    python3 tests/cluster_policy.py ROSTER.yaml <rendered.yaml
"""
import base64
import re
import sys
from pathlib import Path

import yaml

inputs = yaml.safe_load(open(sys.argv[1]))["spec"]["defaultValues"]
roster = inputs["admins"]
storage_class = inputs.get("storageClass")  # absent: the claim names no class
docs = [d for d in yaml.safe_load_all(sys.stdin) if d]
failed = []

# The Roster keys the ResourceSet template reads: `inputs.x` and `$a.x` must be
# there, `get inputs "x"` and `dig "x"` may be. A key outside these (a Roster
# kept from another network in an older format, say) would be silently ignored.
template = (Path(__file__).resolve().parent.parent / "manifests/devcontainer/resourceset.yaml").read_text()
TOP_REQUIRED = set(re.findall(r"\binputs\.(\w+)", template))
TOP_OPTIONAL = set(re.findall(r'\bget inputs "(\w+)"', template))
ADMIN_REQUIRED = set(re.findall(r"\$a\.(\w+)", template))
ADMIN_OPTIONAL = set(re.findall(r'\bdig "(\w+)"', template))

DEFAULT_RESOURCES = {"requests": {"cpu": "250m", "memory": "512Mi"}, "limits": {"cpu": "2", "memory": "4Gi"}}
WANT_PATHS = {"workspace": "/home/dev/workspace", ".kube": "/home/dev/.kube", ".secrets": "/home/dev/.secrets",
              ".devc/personal": "/home/dev/.devc/personal", "hostkeys": "/var/lib/devc/hostkeys",
              ".local": "/home/dev/.local"}


def check(desc, ok):
    print(("ok   " if ok else "FAIL ") + desc)
    if not ok:
        failed.append(desc)


def of(kind):
    return [d for d in docs if d["kind"] == kind]


def site_value(cm, key):
    # A ConfigMap key from data, or decoded from binaryData (Site Config).
    if key in cm.get("data", {}):
        return cm["data"][key]
    return base64.b64decode(cm.get("binaryData", {}).get(key, "")).decode(errors="replace")


def named(kind, name):
    return next((d for d in of(kind) if d["metadata"]["name"] == name), None)


ns = (of("Namespace") or [None])[0]
check("renders a Namespace", ns is not None)
if ns is None:
    sys.exit(1)
labels = ns["metadata"].get("labels", {})
check("namespace enforces Pod Security restricted", labels.get("pod-security.kubernetes.io/enforce") == "restricted")
check("every namespaced object is in the Devcontainer Namespace",
      all(d["metadata"].get("namespace") == ns["metadata"]["name"] for d in docs if d["kind"] != "Namespace"))
check("nothing from the Roster machinery itself is rendered as a workload", not of("ResourceSet"))

check(f"the Roster has every key the ResourceSet reads ({', '.join(sorted(TOP_REQUIRED))}) and no other "
      f"but {', '.join(sorted(TOP_OPTIONAL))}",
      TOP_REQUIRED <= set(inputs) <= TOP_REQUIRED | TOP_OPTIONAL)
check(f"every Roster entry has {', '.join(sorted(ADMIN_REQUIRED))} and no other key but "
      f"{', '.join(sorted(ADMIN_OPTIONAL))}",
      all(ADMIN_REQUIRED <= set(a) <= ADMIN_REQUIRED | ADMIN_OPTIONAL for a in roster))

names = [a["name"] for a in roster]
ports = [a["port"] for a in roster]
check("the Roster's names and ports are each unique", len(set(names)) == len(names) and len(set(ports)) == len(ports))
sts_all = of("StatefulSet")
check("one StatefulSet per Roster entry and no others", sorted(s["metadata"]["name"] for s in sts_all) == sorted(f"devc-{n}" for n in names))

gw = (of("Gateway") or [None])[0]
lis = [l for l in (gw or {}).get("spec", {}).get("listeners") or [] if l.get("protocol") == "TCP"]
if roster:
    check("renders exactly one shared Gateway", gw is not None and len(of("Gateway")) == 1)
    check("the Gateway has exactly one TCP listener per Roster entry, on the Roster's ports",
          sorted(l["port"] for l in lis) == sorted(ports) and len(lis) == len(gw["spec"]["listeners"]))
    check("every Gateway listener admits only Routes from its own namespace",
          bool(lis) and all(l.get("allowedRoutes", {}).get("namespaces", {}).get("from") == "Same" for l in lis))
    want_addr = inputs.get("gatewayAddress")
    want_addr = None if want_addr in (None, "", "none") else want_addr
    addrs = (gw or {}).get("spec", {}).get("addresses")
    if want_addr:
        check(f"the Gateway's address is pinned to the Roster's gatewayAddress {want_addr}",
              addrs == [{"type": "IPAddress", "value": want_addr}])
    else:
        check("with no gatewayAddress (or `none`) the Gateway pins no address", not addrs)
else:
    # A Gateway needs a listener; an invalid one would block pruning the last admin.
    check("an empty Roster renders no Gateway", gw is None)
check("one TCPRoute per Roster entry and no others", len(of("TCPRoute")) == len(roster))

per_admin = {}
for a in roster:
    n = a["name"]
    print(f"-- admin {n}")
    sts = named("StatefulSet", f"devc-{n}")
    check(f"[{n}] renders a StatefulSet", sts is not None)
    if sts is None:
        continue
    spec = sts["spec"]
    pod = spec["template"]["spec"]
    c = pod["containers"][0]
    psc = pod.get("securityContext", {})
    sc = c.get("securityContext", {})

    check(f"[{n}] one replica, OnDelete update strategy, serviceName set",
          spec["replicas"] == 1 and spec["updateStrategy"]["type"] == "OnDelete" and bool(spec.get("serviceName")))
    host, _, rest = c["image"].partition("/")
    tag = c["image"].rsplit(":", 1)[-1] if ":" in rest else ""
    check(f"[{n}] image comes from a Registry host, pinned to a tag other than latest",
          "." in host and host != "docker.io" and tag not in ("", "latest"))

    # Pod Security restricted
    check(f"[{n}] pod runs as non-root, no container as uid 0",
          (psc.get("runAsNonRoot") is True or sc.get("runAsNonRoot") is True)
          and all(x.get("securityContext", {}).get("runAsUser", psc.get("runAsUser", 1)) != 0
                  for x in pod["containers"] + pod.get("initContainers", [])))
    check(f"[{n}] seccomp RuntimeDefault", (psc.get("seccompProfile") or sc.get("seccompProfile") or {}).get("type") == "RuntimeDefault")
    check(f"[{n}] no privilege escalation, all capabilities dropped, not privileged",
          sc.get("allowPrivilegeEscalation") is False and sc.get("capabilities", {}).get("drop") == ["ALL"]
          and not sc.get("capabilities", {}).get("add") and not sc.get("privileged"))
    check(f"[{n}] no host namespaces or host ports",
          not any(pod.get(k) for k in ("hostNetwork", "hostPID", "hostIPC")) and not any("hostPort" in p for p in c.get("ports", [])))
    check(f"[{n}] only restricted volume types",
          all(set(v) - {"name"} <= {"configMap", "secret", "emptyDir", "projected", "persistentVolumeClaim", "downwardAPI", "csi", "ephemeral"}
              for v in pod.get("volumes", [])))
    check(f"[{n}] the Pod has no Kubernetes API credentials", pod.get("automountServiceAccountToken") is False)
    check(f"[{n}] pod fsGroup lets uid 1000 write the volume", psc.get("fsGroup") == 1000)
    check(f"[{n}] sshd port 2222 is exposed", any(p["containerPort"] == 2222 for p in c.get("ports", [])))
    probe = c.get("readinessProbe", {})
    check(f"[{n}] readiness runs devc-ready on the sshd port (an exec, not a TCP connection sshd would log)",
          "tcpSocket" not in probe and probe.get("exec", {}).get("command") == ["devc-ready", "2222"])

    # Volume layout
    claims = {t["metadata"]["name"]: t for t in spec.get("volumeClaimTemplates", [])}
    check(f"[{n}] one State Directory claim, 20Gi on {storage_class or 'the default class'}, ReadWriteOnce",
          len(claims) == 1 and all(t["spec"].get("storageClassName") == storage_class
                                   and t["spec"]["resources"]["requests"]["storage"] == "20Gi"
                                   and t["spec"]["accessModes"] == ["ReadWriteOnce"] for t in claims.values()))
    state = next(iter(claims), None)
    mounts = {m["mountPath"]: m for m in c["volumeMounts"] if m["name"] == state}
    check(f"[{n}] the volume is mounted at exactly the six listed paths, each its own subPath",
          {m.get("subPath"): p for p, m in mounts.items()} == WANT_PATHS)

    # Site Config
    vols = {v["name"]: v for v in pod["volumes"]}
    site = [m for m in c["volumeMounts"] if m["mountPath"].startswith("/etc/devcontainer/site")]
    check(f"[{n}] Site Config is mounted read-only", bool(site) and all(m.get("readOnly") is True for m in site))
    ca = [m for m in site if m["mountPath"].startswith("/etc/devcontainer/site/ca/") and m["mountPath"].endswith(".crt")]
    check(f"[{n}] Site Config CAs land as ca/*.crt single files (subPath): the image rejects symlinks, which a ConfigMap directory mount is made of",
          bool(ca) and all(m.get("subPath") for m in ca))
    check(f"[{n}] Site Config comes from the shared site-config ConfigMap",
          bool(site) and all(vols[m["name"]].get("configMap", {}).get("name") == "site-config" for m in site)
          and named("ConfigMap", "site-config") is not None)
    cm = named("ConfigMap", "site-config")
    check(f"[{n}] each mounted CA key exists in the ConfigMap and holds a certificate",
          cm is not None and all("BEGIN CERTIFICATE" in site_value(cm, m["subPath"]) for m in ca))

    # Resources, with the Roster's overrides
    want = {k: {**DEFAULT_RESOURCES[k], **a.get("resources", {}).get(k, {})} for k in DEFAULT_RESOURCES}
    check(f"[{n}] requests and limits are the defaults with the Roster's overrides applied", c.get("resources") == want)

    # Key list: this admin's own ConfigMap, holding exactly the Roster's key
    km = [m for m in c["volumeMounts"] if m["mountPath"].startswith("/etc/devc/") or m["mountPath"] == "/etc/devc"]
    check(f"[{n}] the key list is mounted read-only as the whole directory /etc/devc (no subPath, which the kubelet never updates in a running Pod)",
          len(km) == 1 and km[0]["mountPath"] == "/etc/devc" and km[0].get("readOnly") is True
          and not km[0].get("subPath") and not km[0].get("subPathExpr"))
    kname = vols.get(km[0]["name"], {}).get("configMap", {}).get("name") if km else None
    kcm = named("ConfigMap", kname) if kname else None
    keys = [l for l in (kcm or {}).get("data", {}).get("authorized_keys", "").splitlines() if l.strip() and not l.startswith("#")]
    check(f"[{n}] the key list is exactly the Roster's public key and no private key",
          keys == [a["publicKey"].strip()] and "PRIVATE KEY" not in str(kcm))

    # Exposure: this admin's listener -> route -> Service -> this Pod only
    sect = next((l for l in lis if l["name"] == f"ssh-{n}"), None)
    check(f"[{n}] has a Gateway listener on port {a['port']}", sect is not None and sect["port"] == a["port"])
    route = named("TCPRoute", f"devc-{n}-ssh")
    check(f"[{n}] has a TCPRoute attached to its own listener",
          route is not None and gw is not None and len(route["spec"]["parentRefs"]) == 1
          and route["spec"]["parentRefs"][0]["name"] == gw["metadata"]["name"]
          and route["spec"]["parentRefs"][0].get("sectionName") == f"ssh-{n}")
    be = route["spec"]["rules"][0]["backendRefs"][0] if route else {}
    svc = named("Service", be.get("name", ""))
    plabels = sts["spec"]["template"]["metadata"]["labels"]
    check(f"[{n}] the route's backend is a ClusterIP Service on the sshd port selecting this Pod",
          svc is not None and be.get("port") == 2222 and any(p["port"] == 2222 for p in svc["spec"]["ports"])
          and svc["spec"].get("clusterIP") != "None"
          and all(plabels.get(k) == v for k, v in svc["spec"]["selector"].items()))
    check(f"[{n}] the route has a single backend and the Service selects by this admin's own label",
          route is not None and len(route["spec"]["rules"]) == 1 and len(route["spec"]["rules"][0]["backendRefs"]) == 1
          and svc is not None and svc["spec"]["selector"].get("devcontainer/admin") == n)
    headless = named("Service", spec["serviceName"])
    check(f"[{n}] the StatefulSet's governing Service is headless and selects this Pod",
          headless is not None and headless["spec"].get("clusterIP") == "None"
          and all(plabels.get(k) == v for k, v in headless["spec"]["selector"].items()))

    per_admin[n] = {"sts": sts, "claim": state, "kcm": kname, "port": a["port"], "listener": f"ssh-{n}",
                    "selector": svc["spec"]["selector"] if svc else {},
                    "pvcs": {c2["name"] for c2 in pod["volumes"] if "persistentVolumeClaim" in c2},
                    "cms": {v["configMap"]["name"] for v in pod["volumes"] if "configMap" in v}}

# Isolation between admins
print("-- isolation")
if len(per_admin) > 1:
    def distinct(desc, vals):
        vals = list(vals)
        check(desc, len(vals) == len(set(vals)))
    distinct("Pod (StatefulSet) names are distinct", (p["sts"]["metadata"]["name"] for p in per_admin.values()))
    distinct("volume claim names, once per-Pod, are distinct",
             (f"{p['claim']}-{p['sts']['metadata']['name']}-0" for p in per_admin.values()))
    distinct("key list ConfigMap names are distinct", (p["kcm"] for p in per_admin.values()))
    distinct("Gateway ports are distinct", (p["port"] for p in per_admin.values()))
    distinct("Pod selectors are distinct", (str(sorted(p["selector"].items())) for p in per_admin.values()))
for n, p in per_admin.items():
    others = [q for m, q in per_admin.items() if m != n]
    owned = {f"devc-{n}-authorized-keys", "site-config"}
    check(f"[{n}] the Pod mounts only its own key list and the shared Site Config, never another admin's",
          p["cms"] == owned)
    check(f"[{n}] the Pod references no persistent volume claim directly (only its own claim template)", not p["pvcs"])
    other_text = " ".join(str(q["sts"]) for q in others)
    own_pub = next(a["publicKey"] for a in roster if a["name"] == n)
    check(f"[{n}] its key does not appear in any other admin's Pod, and no other admin's name or key appears in its Pod",
          own_pub not in other_text and all(m == n or (f"devc-{m}" not in str(p["sts"]) and a2["publicKey"] not in str(p["sts"]))
                                            for m in per_admin for a2 in roster if a2["name"] == m))
    other_kcm = [named("ConfigMap", q["kcm"]) for q in others]
    check(f"[{n}] its key is not in any other admin's key list", all(own_pub not in str(k) for k in other_kcm))

# NetworkPolicy: every Devcontainer Pod is selected; ingress only from the
# shared Gateway's Pod on sshd's port; egress to DNS and outside the Pod network.
pols = of("NetworkPolicy")
sel = {"app.kubernetes.io/name": "devcontainer"}
pol = next((q for q in pols if q["spec"].get("podSelector", {}).get("matchLabels") == sel), None)
check("a NetworkPolicy selects every Devcontainer Pod, for ingress and egress",
      pol is not None and set(pol["spec"].get("policyTypes", [])) == {"Ingress", "Egress"}
      and all(sel.items() <= s_["spec"]["template"]["metadata"]["labels"].items() for s_ in sts_all))
if pol:
    ing = pol["spec"].get("ingress", [])
    check("ingress comes only from the shared Gateway's Pod, on port 2222",
          len(ing) == 1 and ing[0].get("from") == [{"podSelector": {"matchLabels": {"gateway.networking.k8s.io/gateway-name": "devcontainer"}}}]
          and ing[0].get("ports") == [{"port": 2222, "protocol": "TCP"}])
    blocks = [t["ipBlock"] for r in pol["spec"].get("egress", []) for t in r.get("to", []) if "ipBlock" in t]
    check("egress to addresses outside the cluster excludes the Pod network (no tunnelling into other Pods)",
          len(blocks) == 1 and blocks[0]["cidr"] == "0.0.0.0/0" and len(blocks[0].get("except", [])) == 1)
    dns = [r for r in pol["spec"].get("egress", []) if any("podSelector" in t for t in r.get("to", []))]
    check("egress to other Pods is only cluster DNS on port 53",
          len(dns) == 1 and {p_["port"] for p_ in dns[0].get("ports", [])} == {53})

sys.exit(1 if failed else 0)
