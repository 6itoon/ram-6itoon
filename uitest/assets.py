"""Certificates, profiles, a pairing file and an app to test installing with."""
import base64, datetime, os, plistlib, shutil, subprocess, sys, urllib.request, zipfile
out = "/tmp/assets"; os.makedirs(out, exist_ok=True); os.chdir(out)
ssl = next(p for p in ("/usr/local/opt/openssl@3/bin/openssl", "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/bin/openssl") if os.path.exists(p))
def run(*a): subprocess.run(a, check=True, stderr=subprocess.DEVNULL)
TEAM = "AB12CD34EF"; ID = f"com.aigch.getMoreRam.{TEAM}"
open("ca.cnf", "w").write("basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign,digitalSignature\n")
open("leaf.cnf", "w").write("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n")
run(ssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "900", "-subj", "/C=US/O=Test/CN=Test CA", "-addext", "keyUsage=critical,keyCertSign,cRLSign,digitalSignature")
run(ssl, "req", "-newkey", "rsa:2048", "-nodes", "-keyout", "leaf.key", "-out", "leaf.csr", "-subj", f"/CN=iPhone Developer: Mock/OU={TEAM}/O=Mock/C=US")
run(ssl, "x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial", "0x0A1B2C3D", "-days", "300", "-extfile", "leaf.cnf", "-out", "leaf.pem")
run(ssl, "x509", "-in", "leaf.pem", "-outform", "der", "-out", "leaf.der")
# The ciphers SideStore's own export uses.
run(ssl, "pkcs12", "-export", "-legacy", "-inkey", "leaf.key", "-in", "leaf.pem", "-certfile", "ca.pem", "-passout", "pass:side pass", "-out", "id.p12")
open("p12.b64", "w").write(base64.b64encode(open("id.p12", "rb").read()).decode())
run(ssl, "genpkey", "-algorithm", "ed25519", "-outform", "der", "-out", "ed.der")
run(ssl, "pkey", "-inform", "der", "-in", "ed.der", "-pubout", "-outform", "der", "-out", "ed.pub")
pairing = plistlib.dumps({"private_key": open("ed.der", "rb").read()[-32:], "public_key": open("ed.pub", "rb").read()[-32:], "identifier": "TEST"})
open("pairing.b64", "w").write(base64.b64encode(pairing).decode())
now = datetime.datetime.utcnow()
def profile(bundle, extra={}):
    ent = {"application-identifier": f"{TEAM}.{bundle}", "com.apple.developer.team-identifier": TEAM, "get-task-allow": True, "keychain-access-groups": [f"{TEAM}.*"]}; ent.update(extra)
    plistlib.dump({"Name": bundle, "TeamIdentifier": [TEAM], "Entitlements": ent, "DeveloperCertificates": [open("leaf.der", "rb").read()], "UUID": "0", "CreationDate": now, "ExpirationDate": now + datetime.timedelta(days=7)}, open("p.plist", "wb"))
    run(ssl, "cms", "-sign", "-nodetach", "-binary", "-in", "p.plist", "-signer", "ca.pem", "-inkey", "ca.key", "-outform", "DER", "-out", f"{bundle}.mobileprovision")
group = {"com.apple.security.application-groups": [f"group.test.{TEAM}"]}
profile(f"com.SideStore.SideStore.{TEAM}", {"com.apple.security.application-groups": [f"group.com.SideStore.SideStore.{TEAM}"]}); profile(ID, {**group, "com.apple.developer.kernel.increased-memory-limit": True}); profile(ID + ".widget", group)
# A real iPhone app, with an extension and app groups added.
urllib.request.urlretrieve("https://github.com/6itoon/ram-6itoon/releases/download/v1.4.3/ram-6itoon-v1.4.3.ipa", "real.ipa")
subprocess.run(["ditto", "-x", "-k", "real.ipa", "app"], check=True)
app = "app/Payload/GetMoreRam.app"; ext = app + "/PlugIns/W.appex"; os.makedirs(ext); os.makedirs(app + "/Watch/x")
info = plistlib.load(open(app + "/Info.plist", "rb"))
info["CFBundleDisplayName"] = "Test App"; info["UISupportedDevices"] = ["iPhone1,1"]
plistlib.dump(info, open(app + "/Info.plist", "wb"), fmt=plistlib.FMT_BINARY)
shutil.copy(app + "/GetMoreRam", ext + "/W")
plistlib.dump({"CFBundleIdentifier": "com.aigch.getMoreRam.widget", "CFBundleExecutable": "W", "CFBundleVersion": "1", "CFBundlePackageType": "XPC!", "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}}, open(ext + "/Info.plist", "wb"))
plistlib.dump({"com.apple.security.application-groups": ["group.test"]}, open("ent.plist", "wb"))
for b in (ext, app): run("codesign", "-f", "-s", "-", "--entitlements", "ent.plist", b)
os.makedirs("www", exist_ok=True)
subprocess.run(["ditto", "-c", "-k", "--keepParent", "app/Payload", "www/Test.ipa"], check=True)
open("www/broken.ipa", "w").write("not a zip")
print("assets ready", os.path.getsize("www/Test.ipa"))
