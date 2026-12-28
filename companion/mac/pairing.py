"""Issue a private, single-client mTLS pairing. The signing key is never written to disk."""

import datetime
import ipaddress
import os
import ssl
import zipfile
from pathlib import Path

from agent import ROOT
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

PRIVATE = ROOT / "dist/private"
BUNDLE = "Commander-Windows-PRIVATE.zip"


def check_address(address):
    ip = ipaddress.IPv4Address(address)
    if not (
        ip.is_loopback
        or ip in ipaddress.ip_network("100.64.0.0/10")
        or any(ip in ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
    ):
        raise ValueError("Use a private Mac IPv4 address or localhost.")
    return str(ip)


def generate(directory, address, port):
    host = check_address(address)
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    client = directory / "pair"
    client.mkdir(mode=0o700)
    now = datetime.datetime.now(datetime.UTC)
    ca_key = ec.generate_private_key(ec.SECP256R1())
    ca = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Commander Pair")])
    for name in ("ca", "server", "client"):
        folder = client if name == "client" else directory
        key = ca_key if name == "ca" else ec.generate_private_key(ec.SECP256R1())
        subject = ca if name == "ca" else x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
        cert = (
            x509.CertificateBuilder()
            .subject_name(subject)
            .issuer_name(ca)
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(minutes=5))
            .not_valid_after(now + datetime.timedelta(days=365))
            .public_key(key.public_key())
            .add_extension(
                x509.BasicConstraints(ca=name == "ca", path_length=0 if name == "ca" else None), True
            )
            .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), False)
            .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), False)
            .add_extension(
                x509.KeyUsage(
                    digital_signature=True,
                    content_commitment=False,
                    key_encipherment=False,
                    data_encipherment=False,
                    key_agreement=False,
                    key_cert_sign=name == "ca",
                    crl_sign=name == "ca",
                    encipher_only=False,
                    decipher_only=False,
                ),
                True,
            )
        )
        if name != "ca":
            usage = ExtendedKeyUsageOID.SERVER_AUTH if name == "server" else ExtendedKeyUsageOID.CLIENT_AUTH
            cert = cert.add_extension(x509.ExtendedKeyUsage([usage]), False)
            if name == "server":
                cert = cert.add_extension(x509.SubjectAlternativeName([x509.DNSName("factorio-mac")]), False)
            filename = folder / (name + ".key")
            with filename.open("xb") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(
                    key.private_bytes(
                        serialization.Encoding.PEM,
                        serialization.PrivateFormat.PKCS8,
                        serialization.NoEncryption(),
                    )
                )
        pem = cert.sign(ca_key, hashes.SHA256()).public_bytes(serialization.Encoding.PEM)
        (folder / (name + ".pem")).write_bytes(pem)
        if name == "ca":
            (client / "ca.pem").write_bytes(pem)
    (client / "mac.txt").write_text(f"{host}:{port}\n")


def package(directory=PRIVATE):
    import json
    from tempfile import TemporaryDirectory

    mod = ROOT / "mod/factorio_ai_bridge"
    info = json.loads((mod / "info.json").read_text())
    folder = info["name"] + "_" + info["version"]
    with TemporaryDirectory() as tmp:
        plugin = Path(tmp) / (folder + ".zip")
        with zipfile.ZipFile(plugin, "w", zipfile.ZIP_DEFLATED) as z:
            z.write(ROOT / "LICENSE", folder + "/LICENSE.txt")
            for path in sorted(mod.rglob("*")):
                if path.suffix in (".lua", ".cfg", ".json") and path.is_file():
                    z.write(path, folder + "/" + path.relative_to(mod).as_posix())
        with zipfile.ZipFile(directory / BUNDLE, "w", zipfile.ZIP_DEFLATED) as z:
            os.chmod(directory / BUNDLE, 0o600)
            z.write(plugin, plugin.name)
            z.write(ROOT / "dist/FactoryBridge.exe", "FactoryBridge.exe")
            z.write(ROOT / "companion/Windows.txt", "START HERE.txt")
            z.write(ROOT / "LICENSE", "LICENSE.txt")
            for item in ("client.key", "client.pem", "ca.pem", "mac.txt"):
                z.write(directory / "pair" / item, "pair/" + item)


def tls_context(directory):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    ctx.load_cert_chain(directory / "server.pem", directory / "server.key")
    ctx.load_verify_locations(cafile=directory / "ca.pem")
    ctx.verify_mode = ssl.CERT_REQUIRED
    return ctx
