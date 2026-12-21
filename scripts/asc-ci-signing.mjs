#!/usr/bin/env node
import crypto from "node:crypto";
import fs from "node:fs";

/**
 * Manages ephemeral "Created via API" DEVELOPMENT certificates on GitHub Actions
 * so `xcodebuild archive -allowProvisioningUpdates` never hits Apple's per-team
 * DEVELOPMENT certificate cap on stateless CI runners.
 *
 * Safety invariants:
 *  - ONLY inspects DEVELOPMENT / IOS_DEVELOPMENT certificates (never DISTRIBUTION).
 *  - ONLY revokes certificates whose displayName is "Created via API" (never user/Mac certs).
 *
 * Usage:
 *   node scripts/asc-ci-signing.mjs pre  /tmp/asc-pre-certs.json
 *   node scripts/asc-ci-signing.mjs post /tmp/asc-pre-certs.json
 */

function base64UrlEncode(buf) {
  return Buffer.from(buf)
    .toString("base64")
    .replace(/=/g, "")
    .replace(/\+/g, "-")
    .replace(/\//g, "_");
}

export function createAscJwt({ keyId, issuerId, privateKeyPem }) {
  const now = Math.floor(Date.now() / 1000);
  const header = { alg: "ES256", kid: keyId, typ: "JWT" };
  const payload = {
    iss: issuerId,
    iat: now - 10,
    exp: now + 900,
    aud: "appstoreconnect-v1",
  };
  const signingInput = `${base64UrlEncode(JSON.stringify(header))}.${base64UrlEncode(
    JSON.stringify(payload)
  )}`;
  const sig = crypto.sign("sha256", Buffer.from(signingInput, "utf8"), {
    key: privateKeyPem,
    dsaEncoding: "ieee-p1363",
  });
  return `${signingInput}.${base64UrlEncode(sig)}`;
}

async function ascRequest(method, urlPath, token) {
  const res = await fetch(`https://api.appstoreconnect.apple.com${urlPath}`, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/json",
    },
  });
  if (method === "DELETE" && (res.status === 204 || res.status === 200)) {
    return null;
  }
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`ASC API ${method} ${urlPath} failed (${res.status}): ${text}`);
  }
  return text ? JSON.parse(text) : null;
}

const DEV_CERT_TYPES = new Set(["DEVELOPMENT", "IOS_DEVELOPMENT"]);

function getCertSubject(cert) {
  try {
    const b64 = cert?.attributes?.certificateContent;
    if (!b64) return "";
    const x509 = new crypto.X509Certificate(Buffer.from(b64, "base64"));
    return x509.subject || "";
  } catch {
    return "";
  }
}

function isEphemeralApiDevCert(cert) {
  const type = cert?.attributes?.certificateType || "";
  if (!DEV_CERT_TYPES.has(type)) return false;
  const displayName = (cert?.attributes?.displayName || "").trim();
  const name = (cert?.attributes?.name || "").trim();
  const subject = getCertSubject(cert);
  return (
    /Created via API/i.test(displayName) ||
    /Created via API/i.test(name) ||
    /Created via API/i.test(subject)
  );
}

async function listDevCerts(token) {
  const json = await ascRequest(
    "GET",
    "/v1/certificates?filter[certificateType]=DEVELOPMENT,IOS_DEVELOPMENT&limit=200",
    token
  );
  return Array.isArray(json?.data) ? json.data : [];
}

async function main() {
  const mode = process.argv[2];
  const snapshotPath = process.argv[3] || "/tmp/asc-pre-certs.json";
  const keyId = process.env.ASC_KEY_ID;
  const issuerId = process.env.ASC_ISSUER_ID;
  const keyPath = process.env.ASC_KEY_PATH;

  if (!mode || !["pre", "post"].includes(mode)) {
    console.error("Usage: asc-ci-signing.mjs <pre|post> [snapshotPath]");
    process.exit(1);
  }
  if (!keyId || !issuerId || !keyPath || !fs.existsSync(keyPath)) {
    console.log("[asc-ci-signing] Missing ASC credentials; skipping.");
    return;
  }

  const privateKeyPem = fs.readFileSync(keyPath, "utf8");
  const token = createAscJwt({ keyId, issuerId, privateKeyPem });

  if (mode === "pre") {
    const certs = await listDevCerts(token);
    console.log(
      `[asc-ci-signing] Found ${certs.length} DEVELOPMENT certificate(s):`,
      certs.map((c) => `${c.id} (${c.attributes?.certificateType}: "${c.attributes?.displayName}")`)
    );

    const ephemeral = certs
      .filter(isEphemeralApiDevCert)
      .sort((a, b) =>
        String(a.attributes?.expirationDate || "").localeCompare(
          String(b.attributes?.expirationDate || "")
        )
      );

    // Revoke orphaned "Created via API" development certificates from prior disposable CI VMs
    const remainingIds = new Set(certs.map((c) => c.id));
    for (const cert of ephemeral) {
      console.log(
        `[asc-ci-signing] Revoking orphaned CI development cert ${cert.id} ("${cert.attributes?.displayName}")...`
      );
      await ascRequest("DELETE", `/v1/certificates/${cert.id}`, token);
      remainingIds.delete(cert.id);
    }

    fs.writeFileSync(snapshotPath, JSON.stringify([...remainingIds], null, 2), "utf8");
    console.log(`[asc-ci-signing] Saved pre-build cert snapshot (${remainingIds.size} kept).`);
  } else if (mode === "post") {
    let preIds = new Set();
    if (fs.existsSync(snapshotPath)) {
      try {
        preIds = new Set(JSON.parse(fs.readFileSync(snapshotPath, "utf8")));
      } catch {
        // ignore
      }
    }
    const certs = await listDevCerts(token);
    for (const cert of certs) {
      if (!preIds.has(cert.id) && isEphemeralApiDevCert(cert)) {
        console.log(
          `[asc-ci-signing] Cleaning up ephemeral CI development cert ${cert.id} minted during this run...`
        );
        await ascRequest("DELETE", `/v1/certificates/${cert.id}`, token);
      }
    }
  }
}

if (process.argv[1] && process.argv[1].replace(/\\/g, "/").endsWith("asc-ci-signing.mjs")) {
  main().catch((err) => {
    console.warn(`[asc-ci-signing] Warning: ${err.message}`);
  });
}
