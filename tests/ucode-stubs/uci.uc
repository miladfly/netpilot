// Test stand-in for the uci module, backed by the JSON file in $NP_UCI_JSON.
let fs = require('fs');
function load() { return json(fs.readfile(getenv('NP_UCI_JSON')) || '{}'); }
function cursor() {
	let db = load();
	return {
		get: function(cfg, sec, opt) { let s = db[cfg]?.[sec]; if (s == null) return null; return opt == null ? s['.type'] : s[opt]; },
		set: function(cfg, sec, opt, val) { db[cfg] ??= {}; if (val == null) { db[cfg][sec] ??= {}; db[cfg][sec]['.type'] = opt; } else { db[cfg][sec] ??= { '.type': 'x' }; db[cfg][sec][opt] = val; } return true; },
		delete: function(cfg, sec, opt) { if (db[cfg]?.[sec] == null) return false; if (opt == null) delete db[cfg][sec]; else delete db[cfg][sec][opt]; return true; },
		foreach: function(cfg, typ, cb) { for (let name in db[cfg] || {}) { let s = db[cfg][name]; if (s['.type'] == typ) { let c = { '.name': name }; for (let k in s) c[k] = s[k]; cb(c); } } },
		commit: function(cfg) { fs.writefile(getenv('NP_UCI_JSON'), sprintf('%J', db)); return true; }
	};
}
return { cursor };
