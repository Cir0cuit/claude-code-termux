// Bun preload probe (BUN_OPTIONS="--preload .../env-probe.js" claude --version): prints the environment the
// launcher handed to the Claude process, plus its execPath. Lines: "CCT_ENV <key>=<value>".
const keys = (process.env.CCT_PROBE_KEYS ||
  "LD_PRELOAD,TERMUX_VERSION,PREFIX,TMPDIR,USER,TZ,BROWSER,BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2,PATH,HOME,LD_LIBRARY_PATH,ARGV0")
  .split(",");
for (const k of keys) console.log(`CCT_ENV ${k}=${process.env[k] === undefined ? "<unset>" : process.env[k]}`);
console.log(`CCT_ENV execPath=${process.execPath}`);
