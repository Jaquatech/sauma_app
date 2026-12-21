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

  const repo = args.repo || process.env.GITHUB_REPOSITORY || "Jaquatech/antigravity-iphone";
  const iconURL = `https://raw.githubusercontent.com/${repo}/main/assets/icon.png`;

  // Ensure all required AltStore / SideStore fields remain populated
  raw.iconURL = raw.iconURL || iconURL;
  raw.tintColor = raw.tintColor || "D97757";
  raw.website = raw.website || `https://github.com/${repo}`;
  raw.featuredApps = raw.featuredApps || [app.bundleIdentifier];

  app.iconURL = app.iconURL || iconURL;
  app.tintColor = app.tintColor || "D97757";
  app.category = app.category || "developer";
  app.screenshots = Array.isArray(app.screenshots) ? app.screenshots : [];

  const versionRaw = args.version || process.env.RELEASE_VERSION || app.versions?.[0]?.version || "1.1.1";
  const version = String(versionRaw).replace(/^v/i, "");
  const tag = `v${version}`;
  const downloadURL =
    args["download-url"] ||
    `https://github.com/${repo}/releases/download/${tag}/AntigravityMobile.ipa`;
  const size = args.size !== undefined ? Number(args.size) || 0 : app.versions?.[0]?.size || 0;
  const date = args.date || new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const notes = args.notes || app.versions?.[0]?.localizedDescription || `Release ${tag}`;

  const nextVersion = {
    version,
    date,
    localizedDescription: notes,
    downloadURL,
    size,
    minOSVersion: "17.0",
  };
  if (args["build-version"]) {
    nextVersion.buildVersion = String(args["build-version"]);
  }
  if (args.sha256) {
    nextVersion.sha256 = String(args.sha256).toLowerCase();
  }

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
