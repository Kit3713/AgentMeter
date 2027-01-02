const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { lstatSync } = require("node:fs");
const { join } = require("node:path");
const { name, version } = require("../package.json");

const root = join(__dirname, "..");
const vsce = require.resolve("@vscode/vsce/vsce");
const list = execFileSync(process.execPath, [vsce, "ls", "--no-dependencies"], {
  cwd: root, encoding: "utf8"
}).trim().split(/\r?\n/).map(file => file.replaceAll("\\", "/"));
const expected = ["LICENSE", "README.md", "package.json", "out/extension.js", "out/install.js",
                  "out/report.js", "out/stream.js", "out/ui.js"];
assert.deepEqual(list.sort(), expected.sort(), "Unexpected VSIX inputs");
assert.ok(lstatSync(join(root, "out")).isDirectory());
for (const file of list) assert.ok(lstatSync(join(root, file)).isFile());

execFileSync(process.execPath, [vsce, "package", "--no-dependencies", "--out", name + "-" + version + ".vsix"],
             { cwd: root, stdio: "inherit" });
