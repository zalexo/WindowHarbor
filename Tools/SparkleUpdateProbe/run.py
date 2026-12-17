"""Install/relaunch two ad-hoc toy apps with an ephemeral signed localhost update."""

import functools
import hashlib
import http.server
import os
from pathlib import Path
import plistlib
import signal
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET


REPO = Path(__file__).resolve().parents[2]


def run(*args):
    return subprocess.check_output([str(arg) for arg in args], text=True).strip()


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def probe(root):
    identifier = "info.mind-tech.mac.windowharbor.install-probe.r" + uuid.uuid4().hex
    framework = Path(run("python3", REPO / "scripts/sparkle-artifact.py", REPO,
                         REPO / ".build", run("uname", "-m")))
    binary = root / "SparkleUpdateProbe"
    run("xcrun", "clang", "-fobjc-arc", "-mmacosx-version-min=14.0",
        REPO / "Tools/SparkleUpdateProbe/main.m", "-framework", "AppKit", "-framework", "Sparkle",
        "-F", framework.parent, "-Wl,-rpath,@executable_path/../Frameworks", "-o", binary)
    run("xcrun", "swift", REPO / "Tools/SparkleUpdateProbe/generate-test-key.swift", root)
    os.chmod(root / "test-key", 0o600)
    public_key = (root / "test-public-key").read_text()
    server_root = root / "server"
    server_root.mkdir()
    handler = functools.partial(QuietHandler, directory=str(server_root))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base_url = f"http://127.0.0.1:{server.server_port}"
    events = root / "events.log"
    events.touch()

    def app(parent, version):
        path = parent / "SparkleUpdateProbe.app"
        resources = path / "Contents/Resources"
        resources.mkdir(parents=True)
        (path / "Contents/MacOS").mkdir()
        (path / "Contents/Frameworks").mkdir()
        shutil.copy2(binary, path / "Contents/MacOS/SparkleUpdateProbe")
        run("ditto", framework, path / "Contents/Frameworks/Sparkle.framework")
        info = dict(CFBundleExecutable="SparkleUpdateProbe", CFBundleIdentifier=identifier,
                    CFBundleName="SparkleUpdateProbe", CFBundlePackageType="APPL",
                    CFBundleShortVersionString=f"0.0.{version}", CFBundleVersion=str(version),
                    LSMinimumSystemVersion="14.0", LSUIElement=True, ProbeRoot=str(root),
                    SUFeedURL=base_url + "/appcast.xml", SUPublicEDKey=public_key,
                    SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False,
                    SUAllowsAutomaticUpdates=False, SUEnableSystemProfiling=False,
                    SUVerifyUpdateBeforeExtraction=True,
                    NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--options", "runtime", "--sign", "-", "--entitlements",
            REPO / "Resources/Sparkle-Debug.entitlements", path)
        run("codesign", "--verify", "--deep", "--strict", path)
        return path

    installed = app(root / "installed", 1)
    update = app(root / "update", 2)
    archive = server_root / "update.zip"
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", update, archive)
    signature = run(REPO / ".build/artifacts/sparkle/Sparkle/bin/sign_update",
                    "-f", root / "test-key", "-p", archive)
    sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    ET.register_namespace("sparkle", sparkle)
    rss = ET.Element("rss", version="2.0")
    item = ET.SubElement(ET.SubElement(rss, "channel"), "item")
    ET.SubElement(item, "title").text = "Isolated probe version 2"
    ET.SubElement(item, "enclosure", {
        "url": base_url + "/update.zip", "length": str(archive.stat().st_size),
        "type": "application/octet-stream", f"{{{sparkle}}}version": "2",
        f"{{{sparkle}}}edSignature": signature})
    ET.ElementTree(rss).write(server_root / "appcast.xml", encoding="utf-8", xml_declaration=True)
    print("Starting isolated ad-hoc A -> B update (ephemeral key, localhost feed)", flush=True)
    run("open", "-n", installed)
    deadline = time.monotonic() + 150
    try:
        while time.monotonic() < deadline:
            log = events.read_text()
            if "launched-2" in log:
                current = plistlib.loads((installed / "Contents/Info.plist").read_bytes())
                assert current["CFBundleVersion"] == "2"
                assert "ready-to-install" in log and "termination-request" in log
                assert log.index("termination-delayed") < log.index("termination-approved") < log.index("launched-2")
                run("codesign", "--verify", "--deep", "--strict", installed)
                print(log, end="")
                print("PASS: Sparkle downloaded, verified, installed and relaunched ad-hoc version 2")
                print("Archive SHA256:", hashlib.sha256(archive.read_bytes()).hexdigest())
                return
            if any(error in log for error in ["startup-error", "updater-error", "not-found", "timeout"]):
                raise RuntimeError(log)
            time.sleep(0.25)
        raise TimeoutError(events.read_text())
    finally:
        server.shutdown()
        # Only exact PIDs and cache/defaults domains created by this unique fixture.
        # Never touch another WindowHarbor process or the real app's preferences.
        for line in events.read_text().splitlines():
            if " launched-" not in line:
                continue
            pid = int(line.split()[0])
            command = subprocess.run(["ps", "-p", str(pid), "-o", "command="],
                                     text=True, capture_output=True).stdout
            if str(root) in command and "SparkleUpdateProbe.app/Contents/MacOS/SparkleUpdateProbe" in command:
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
        subprocess.run(["defaults", "delete", identifier],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cache = Path.home() / "Library/Caches" / identifier
        if cache.is_dir() and not cache.is_symlink():
            shutil.rmtree(cache)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="windowharbor-sparkle-update.") as temp:
        probe(Path(temp))
