"""Only for disposable, offline Linux guests."""

import errno
import json
import os
from pathlib import Path
import subprocess
import time

import pexpect
import pyotp


def run(*argv, check=True):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=90)
    if check and result.returncode:
        if argv[0] in ("dpkg", "rpm", "systemctl", "/truncate-test", "runuser"):
            print(result.stderr[-1200:])
        result.check_returncode()
    return result


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def ready():
    version = run("osmanthus", "--version").stdout.split()[1]
    for _ in range(60):
        status = run("osmanthus", "daemon", "status", check=False)
        lines = status.stdout.splitlines()
        if not status.returncode and "Kernel backend: Enforcing" in lines and f"Version: {version}" in lines:
            return
        time.sleep(1)
    print(run("journalctl", "-u", "osmanthusd", "-n", "10", "--no-pager", check=False).stdout)
    raise RuntimeError("daemon not enforcing")


last_step = -1


def approve(*args):
    global last_step
    print("Testing", *args[:3])
    # Never put enrollment data or OTPs in argv, logs or environment variables.
    while int(time.time()) // 30 <= last_step or time.time() % 30 > 25:
        time.sleep(1)
    config = json.loads(Path("/etc/osmanthus/admin/config.json").read_text())
    child = pexpect.spawn("/usr/bin/osmanthus", list(args), encoding="utf8", timeout=60)
    try:
        require(child.expect_exact(["uthenticator code:", pexpect.EOF, pexpect.TIMEOUT]) == 0,
                "missing authentication prompt")
        last_step = int(time.time()) // 30
        child.sendline(pyotp.TOTP(config["totp_secret_base32"]).at(last_step * 30))
        require(child.expect([pexpect.EOF, pexpect.TIMEOUT]) == 0, "authentication timeout")
        output = child.before
    finally:
        child.close(force=True)
    require(child.exitstatus == 0, "authenticated operation failed")
    return output


def recovery():
    global last_step
    print("Testing single-use recovery")
    policy = Path("/etc/osmanthus/policy.json").read_bytes()
    config = Path("/etc/osmanthus/admin/config.json")
    before = json.loads(config.read_text())["totp_secret_base32"]
    reply = approve("policy", "auth", "recovery-code")
    code = reply.split("Recovery code (shown once): ")[1].splitlines()[0]
    require(len(code) == 32 and code not in config.read_text(), "invalid recovery storage")
    for first in [True, False]:
        child = pexpect.spawn("/usr/bin/osmanthus", ["policy", "auth", "recover", "--no-qr"],
                              encoding="utf8", timeout=60)
        try:
            require(child.expect_exact(["Recovery code:", pexpect.EOF, pexpect.TIMEOUT]) == 0,
                    "missing recovery prompt")
            child.sendline(code)
            if first:
                require(child.expect_exact(["New authenticator code:", pexpect.EOF, pexpect.TIMEOUT]) == 0,
                        "missing confirmation prompt")
                secret = child.before.split("?secret=")[1].split("&")[0]
                require(before != secret, "recovery did not rotate the secret")
                last_step = int(time.time()) // 30
                child.sendline(pyotp.TOTP(secret).at(last_step * 30))
            require(child.expect([pexpect.EOF, pexpect.TIMEOUT]) == 0, "recovery timed out")
            if not first:
                require("invalid authenticator code" in child.before, "unexpected replay result")
        finally:
            child.close(force=True)
        require(child.exitstatus == (0 if first else 1), "unexpected recovery exit status")
    require(json.loads(config.read_text())["totp_secret_base32"] == secret, "wrong enrollment")
    require(Path("/etc/osmanthus/policy.json").read_bytes() == policy, "recovery changed policy")
    audit = Path("/etc/osmanthus/admin/audit.jsonl").read_text()
    require(all(value not in audit for value in (code, before, secret)), "credential in audit")
    events = {json.loads(line)["action"] for line in audit.splitlines()}
    require({"policy_recovery_code_issued", "policy_authenticator_recovered",
             "policy_recovery_denied"} <= events, "missing recovery audit")


target = Path("/srv/protected/kept")
rpm_guest = Path("/candidate.rpm").exists()


def denied(operation=target.unlink):
    try:
        operation()
    except PermissionError as error:
        require(error.errno == errno.EPERM, "expected EPERM")
    else:
        raise RuntimeError("operation allowed")
    require(target.read_bytes() == b"kept", "protected contents changed")


def package(name):
    print("Installing", name)
    if rpm_guest:
        path = "/" + name + ".rpm"
        run("rpm", "-U", "--oldpackage", path)
        expected = run("rpm", "-qp", path).stdout.strip()
        require(run("rpm", "-q", "osmanthus").stdout.strip() == expected,
                "wrong RPM installed")
        return
    path = "/" + name + ".deb"
    run("dpkg", "-i", path)
    version = run("dpkg-deb", "-f", path, "Version").stdout.strip()
    require(run("dpkg-query", "-W", "osmanthus").stdout.split()[1] == version,
            "wrong installed version")


def check_socket_permissions():
    # Connect as real guest users so the daemon checks SO_PEERCRED itself.
    def request(user, kind, **fields):
        frame = dict(protocol_version=2, request_id="permission-test", type=kind, **fields)
        result = run("runuser", "-u", user, "--", "/usr/bin/python3", "-c", """
import socket, sys
with socket.socket(socket.AF_UNIX) as client:
    client.settimeout(10)
    client.connect("/run/osmanthus/osmanthusd.sock")
    client.sendall(sys.argv[1].encode() + bytes([10]))
    print(client.makefile().readline())
""", json.dumps(frame))
        return json.loads(result.stdout)

    query = dict(unit="ordinary-ci.service", operation="stop",
                 subject_uid=int(run("id", "-u", "cioperator").stdout), subject_pid=os.getpid())
    require(request("cioperator", "service_control_decision", **query).get("code") == "root_required",
            "ordinary account could query the daemon")
    require(request("polkitd", "service_control_decision", **query)["type"] == "service_control_allowed",
            "Polkit could not query the daemon")
    for kind, fields in [
        ("service_control", dict(unit="guarded-ci.service", operation="stop", authenticator_code="000000")),
        ("maintenance_grant", dict(scope=str(target.parent), actions=["delete"], ttl_seconds=1,
                                   authenticator_code="000000")),
        ("policy_reload", dict(policy=dict(schema_version=1, protected_roots=[]))),
        ("decommission", dict(authenticator_code="000000")),
    ]:
        response = request("polkitd", kind, **fields)
        require(response.get("code") == "root_required", "unexpected Polkit privilege: " + kind)


def services():
    units = ["guarded-ci.service", "ordinary-ci.service"]
    for unit in units:
        Path("/run/systemd/system", unit).write_text(
            "[Service]\nType=oneshot\nRemainAfterExit=yes\nExecStart=/bin/true\n")
    run("systemctl", "daemon-reload")
    run("systemctl", "start", *units)
    approve("policy", "service", "add", "--unit", units[0], "--action", "stop")
    check_socket_permissions()
    # Allow both test units after the packaged rule to detect blanket denials.
    Path("/etc/polkit-1/rules.d/99-ci.rules").write_text("""
polkit.addRule(function(action, subject) {
    if (subject.user == "cioperator" && action.id == "org.freedesktop.systemd1.manage-units"
        && ["stop", "restart"].indexOf(action.lookup("verb")) >= 0
        && ["guarded-ci.service", "ordinary-ci.service"].indexOf(action.lookup("unit")) >= 0)
        return polkit.Result.YES;
});
""")
    run("systemctl", "restart", "polkit.service")
    stop = ["runuser", "-u", "cioperator", "--", "systemctl", "--no-ask-password", "stop"]
    def blocked():
        for verb in ("stop", "restart"):
            require(run(*stop[:-1], verb, units[0], check=False).returncode != 0,
                    "protected operation allowed: " + verb)
        run("systemctl", "is-active", units[0])

    blocked()
    run("systemctl", "stop", "osmanthusd")
    denied()
    blocked()
    run("systemctl", "start", "osmanthusd")
    ready()
    audit = Path("/var/log/osmanthus/audit.jsonl")
    audit.chmod(0o400)
    try:
        blocked()
    finally:
        audit.chmod(0o600)
    run("systemctl", "is-active", units[0])
    run(*stop, units[1])
    approve("service", "stop", units[0])
    for unit in units:
        for _ in range(30):
            if run("systemctl", "is-active", unit, check=False).stdout.strip() == "inactive":
                break
            time.sleep(0.2)
        else:
            raise RuntimeError("stop failed: " + unit)


def main():
    require(Path("/acceptance-guest").exists() and not Path("/etc/osmanthus").exists(),
            "requires fresh CI guest")
    print(os.uname().machine, os.uname().release)
    if not os.path.ismount("/sys/kernel/security"):
        run("mount", "-t", "securityfs", "securityfs", "/sys/kernel/security")
    require("bpf" in Path("/sys/kernel/security/lsm").read_text().strip().split(","),
            "BPF LSM inactive")
    for path in ["/sys/kernel/btf/vmlinux", "/sys/fs/cgroup/cgroup.controllers"]:
        require(Path(path).exists(), path + " missing")
    if not os.path.ismount("/sys/fs/bpf"):
        run("mount", "-t", "bpf", "bpf", "/sys/fs/bpf")
    run("useradd", "-m", "-s", "/bin/bash", "cioperator")
    package("previous")
    if rpm_guest:
        require(run("rpm", "-qp", "/candidate.rpm").stdout != run("rpm", "-q", "osmanthus").stdout,
                "RPM baseline equals candidate")
    else:
        previous = run("dpkg-query", "-W", "osmanthus").stdout.split()[1]
        candidate = run("dpkg-deb", "-f", "/candidate.deb", "Version").stdout.strip()
        run("dpkg", "--compare-versions", previous, "lt", candidate)
    # rc.1 assumes the two-argument inode_setattr hook. Only the Ubuntu
    # baseline can run it. Exercise offline package transitions on newer hosts.
    distribution = Path("/acceptance-guest").read_text().strip()
    require(distribution in {"ubuntu", "debian", "fedora"}, "unexpected guest")
    live_upgrade = distribution == "ubuntu"
    transitions = ["candidate", "previous", "candidate"]
    if not live_upgrade:
        print("Offline package upgrade and rollback before initial enrollment")
        for name in transitions:
            package(name)
    run("osmanthus", "policy", "init", "--no-qr", "--account", "ci")
    run("systemctl", "enable", "--now", "osmanthusd")
    ready()
    root = str(target.parent)
    target.parent.mkdir()
    target.write_bytes(b"kept")
    approve("policy", "protect", "add", "--path", root, "--action", "delete")
    denied()
    if live_upgrade:
        for name in transitions:
            package(name)
            ready()
            denied()
    else:
        run("systemctl", "restart", "osmanthusd")
        ready()
        denied()
    recovery()
    denied()
    require(run("rm", target, check=False).returncode != 0 and target.exists(), "rm allowed")
    outside = Path("/srv/outside")
    outside.touch()
    run("rm", outside)
    for action in ["truncate", "write"]:
        folder = Path("/srv", action)
        folder.mkdir()
        sample = folder / "sample"
        sample.write_bytes(b"kept")
        approve("policy", "protect", "add", "--path", str(folder), "--action", action)
        if action == "truncate":
            run("/truncate-test", "--root", folder, "--acknowledge-disposable-root")
        else:
            def write():
                with sample.open("r+b", buffering=0) as stream:
                    stream.write(b"lost")
            denied(write)
            require(sample.read_bytes() == b"kept", "write changed data")

    approve("policy", "maintenance", "set", "--default", "5m", "--maximum", "8h")
    lease = approve("maintenance", "grant", "--path", root, "--action", "delete",
                    "--for", "8h").split("Maintenance lease: ")[1].splitlines()[0]
    run("systemd-run", "--wait", "--pipe", "--working-directory=/", "/usr/bin/python3",
        "-c", "from installed import denied; denied()")
    target.unlink()
    target.write_bytes(b"kept")
    approve("maintenance", "revoke", lease)
    denied()
    approve("maintenance", "pause", "--path", root, "--for", "10s")
    target.unlink()
    target.write_bytes(b"kept")
    time.sleep(11)
    denied()
    approve("maintenance", "pause", "--path", root, "--for", "5m")
    run("systemctl", "restart", "osmanthusd")
    ready()
    denied()
    require("No active" in run("osmanthus", "maintenance", "list").stdout, "lease survived")
    uid = run("id", "-u", "cioperator").stdout.strip()
    for verb, shell in [("add", "/usr/bin/osmanthus-shell"), ("remove", "/bin/bash")]:
        args = ["--shell", "/bin/bash"] if verb == "add" else []
        approve("policy", "monitor", verb, uid, *args)
        require(run("getent", "passwd", uid).stdout.strip().endswith(":" + shell),
                "unexpected login shell")
    services()
    approve("daemon", "decommission")
    if rpm_guest:
        run("rpm", "-e", "osmanthus")
    else:
        run("dpkg", "--remove", "osmanthus")
    require(not Path("/sys/fs/bpf/osmanthus").exists(), "pins remain")
    for path in ["/usr/bin/osmanthus", "/usr/bin/osmanthusd", "/usr/bin/osmanthus-shell",
                 "/usr/libexec/osmanthus-polkit", "/usr/share/polkit-1/rules.d/00-osmanthus.rules",
                 "/usr/lib/systemd/system/osmanthusd.service", "/lib/systemd/system/osmanthusd.service"]:
        require(not Path(path).exists(), "retained package file: " + path)
    for path in ["policy.json", "policy.sha256", "admin/config.json", "admin/audit.jsonl"]:
        require(Path("/etc/osmanthus", path).is_file(), "lost " + path)
    events = {json.loads(line)["action"] for line in
              Path("/var/log/osmanthus/audit.jsonl").read_text().splitlines()}
    required = {"resource_blocked", "maintenance_granted", "maintenance_revoked",
                "service_control_blocked", "decommission_authorized"}
    require(required <= events, f"missing events: {required - events}")
    print("OSMANTHUS_ACCEPTANCE_PASS")


if __name__ == "__main__":
    main()
