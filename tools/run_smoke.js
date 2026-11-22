// Runs tools/smoke_test.lua in a Lua interpreter (fengari). Usage: node tools/run_smoke.js
const path = require("path");
const fs = require("fs");
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = require("fengari");

const addonDir = path.join(__dirname, "..", "addon", "ForeverAuction").replace(/\\/g, "/");
const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);

const source = fs.readFileSync(path.join(__dirname, "smoke_test.lua"));
if (lauxlib.luaL_loadbuffer(L, source, source.length, to_luastring("@smoke_test.lua")) !== lua.LUA_OK) {
  console.error(to_jsstring(lua.lua_tostring(L, -1)));
  process.exit(2);
}
lua.lua_pushstring(L, to_luastring(addonDir));
if (lua.lua_pcall(L, 1, 1, 0) !== lua.LUA_OK) {
  console.error(to_jsstring(lua.lua_tostring(L, -1)));
  process.exit(2);
}
process.exit(lua.lua_tointeger(L, -1) === 0 ? 0 : 1);
