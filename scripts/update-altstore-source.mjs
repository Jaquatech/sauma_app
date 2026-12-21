import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SOURCE_PATH = path.resolve(__dirname, "..", "altstore-source.json");

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith("--")) {
      const key = arg.slice(2);
      const next = argv[i + 1];
      if (!next || next.startsWith("--")) {
        out[key] = true;
      } else {
        out[key] = next;
        i++;
      }
    }
  }
  return out;
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const raw = JSON.parse(fs.readFileSync(SOURCE_PATH, "utf8"));
  const app = raw.apps?.[0];
  if (!app) {
    throw new Error("altstore-source.json missing apps[0]");
  }

  const repo = args.repo || process.env.GITHUB_REPOSITORY || "OWNER/REPO";
  const versionRaw = args.version || process.env.RELEASE_VERSION || app.versions?.[0]?.version || "1.1.0";
  const version = String(versionRaw).replace(/^v/i, "");
  const tag = `v${version}`;
  const downloadURL =
    args["download-url"] ||
    `https://github.com/${repo}/releases/download/${tag}/AntigravityMobile.ipa`;
  const size = args.size !== undefined ? Number(args.size) || 0 : app.versions?.[0]?.size || 0;
  const date = args.date || new Date().toISOString().slice(0, 10);
  const notes = args.notes || app.versions?.[0]?.localizedDescription || `Release ${tag}`;

  const nextVersion = {
    version,
    date,
    localizedDescription: notes,
    downloadURL,
    size,
    minOSVersion: "17.0",
  };

  const existing = (app.versions || []).filter((v) => v.version !== version);
  app.versions = [nextVersion, ...existing].slice(0, 15);

  if (args["dry-run"]) {
    console.log(JSON.stringify(raw, null, 2));
    return;
  }

  fs.writeFileSync(SOURCE_PATH, JSON.stringify(raw, null, 2) + "\n", "utf8");
  console.log(`Updated altstore-source.json -> ${tag} (${downloadURL})`);
}

main();
