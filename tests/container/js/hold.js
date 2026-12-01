// Bun preload: keep this Claude process alive (blocked before --version prints) until the file
// $CCT_HOLD_RELEASE exists (max $CCT_HOLD_MAX s). Writes its pid to $CCT_HOLD_READY first.
const fs = require("fs");
const rel = process.env.CCT_HOLD_RELEASE;
if (rel) {
  const max = Number(process.env.CCT_HOLD_MAX || 180) * 1000;
  if (process.env.CCT_HOLD_READY) fs.writeFileSync(process.env.CCT_HOLD_READY, String(process.pid));
  const ia = new Int32Array(new SharedArrayBuffer(4));
  const t0 = Date.now();
  while (!fs.existsSync(rel) && Date.now() - t0 < max) Atomics.wait(ia, 0, 0, 200);
}
