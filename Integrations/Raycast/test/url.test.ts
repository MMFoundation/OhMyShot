import assert from "node:assert/strict";
import { test } from "node:test";
import { captureFormulaURL, commandURL, runPresetURL } from "../src/url.ts";

test("a command without parameters is just the scheme and the name", () => {
  assert.equal(commandURL("ohmyshot", "capture-area"), "ohmyshot://capture-area");
});

test("parameters without a value are left out", () => {
  assert.equal(commandURL("ohmyshot", "capture-area", { action: undefined, x: "" }), "ohmyshot://capture-area");
  assert.equal(
    commandURL("ohmyshot-dev", "capture-window", { action: "pin" }),
    "ohmyshot-dev://capture-window?action=pin",
  );
});

test("a path keeps its spaces and plus signs", () => {
  const url = commandURL("ohmyshot", "pin", { filepath: "/Users/me/Desktop/a+b shot.png" });
  assert.equal(url, "ohmyshot://pin?filepath=%2FUsers%2Fme%2FDesktop%2Fa%2Bb%20shot.png");
  assert.equal(new URL(url).searchParams.get("filepath"), "/Users/me/Desktop/a+b shot.png");
});

test("an encoded path cannot introduce a second linebreaks option", () => {
  assert.equal(
    commandURL("ohmyshot-dev", "capture-text", { filepath: "/tmp/A+B &linebreaks=true.png", linebreaks: "false" }),
    "ohmyshot-dev://capture-text?filepath=%2Ftmp%2FA%2BB%20%26linebreaks%3Dtrue.png&linebreaks=false",
  );
});

test("capture formula opens the screen workflow without a file or parameters", () => {
  assert.equal(captureFormulaURL("ohmyshot"), "ohmyshot://capture-formula");
  assert.equal(captureFormulaURL("ohmyshot-dev"), "ohmyshot-dev://capture-formula");
});

test("a preset UUID is sent as an ID, never as a name", () => {
  const id = "8FFD0A38-9FF5-4C3D-9E65-46235596BEA5";
  assert.equal(runPresetURL("ohmyshot", ` ${id} `), `ohmyshot://run-preset?id=${id}`);
  assert.equal(runPresetURL("ohmyshot-dev", id.toLowerCase()), `ohmyshot-dev://run-preset?id=${id.toLowerCase()}`);
});

test("a preset name is trimmed and encoded as a single query value", () => {
  assert.equal(
    runPresetURL("ohmyshot-dev", " C++ & QA/#1 "),
    "ohmyshot-dev://run-preset?name=C%2B%2B%20%26%20QA%2F%231",
  );
  assert.equal(runPresetURL("ohmyshot", "8ffd0a38"), "ohmyshot://run-preset?name=8ffd0a38");
  assert.throws(() => runPresetURL("ohmyshot", "   "), /name or UUID/);
});
