// Bun preload probe: spawns children the way Claude does and reports each result as
// "CCT_SPAWN <case> ok|fail <detail>". Proves that bionic children still start (no dangling LD_PRELOAD, G9).
const cp = require("child_process");
const P = process.env.PREFIX || "/data/data/com.termux/files/usr";
const script = process.env.CCT_SPAWN_SCRIPT; // optional #!/usr/bin/env bash script
function t(name, fn) {
  try {
    const o = String(fn()).trim().split("\n")[0];
    console.log(`CCT_SPAWN ${name} ok ${o}`);
  } catch (e) {
    const msg = String(e.stderr || e.message || e).trim().split("\n")[0];
    console.log(`CCT_SPAWN ${name} fail rc=${e.status} ${msg}`);
  }
}
const opt = { stdio: ["ignore", "pipe", "pipe"], timeout: 30000 };
t("bash", () => cp.execFileSync(P + "/bin/bash", ["-c", "echo bionic-child-ok"], opt));
t("coreutils", () => cp.execFileSync(P + "/bin/ls", ["-d", "/"], opt));
t("bash-grandchild", () => cp.execFileSync(P + "/bin/bash", ["-c", P + "/bin/date +%Y"], opt));
t("shell-true", () => cp.execSync("echo shell-true-ok", opt));
if (script) t("env-shebang", () => cp.execFileSync(script, [], opt));
