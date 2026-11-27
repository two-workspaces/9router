// Loaded into the 9Router server with `node --require` (see railway-entrypoint.sh).
//
// 9Router asks the npm registry whether a newer `9router` package exists and, when one
// does, shows an Update prompt in the sidebar. That flow shuts the server down and tells
// you to run an npm command on the machine, which can't work in a container: on Railway
// the image is the version, and updates arrive as a template update. So this one lookup
// is answered with an error, which 9Router reads as "no update known".
//
// Only the `9router` package lookup is touched. Every other request, including the
// registry lookup 9Router makes for the Claude Code CLI version, goes through unchanged.
"use strict";

const https = require("https");
const { EventEmitter } = require("events");

const BLOCKED = /^https:\/\/registry\.npmjs\.org\/9router(\/|$|\?)/i;

function target(input) {
  try {
    if (typeof input === "string") return input;
    if (input instanceof URL) return input.href;
    if (input && typeof input === "object") {
      const host = input.hostname || input.host || "";
      return `${input.protocol || "https:"}//${host}${input.path || "/"}`;
    }
  } catch { /* fall through */ }
  return "";
}

function refused() {
  const req = new EventEmitter();
  req.end = () => req;
  req.write = () => true;
  req.destroy = () => req;
  req.abort = () => {};
  req.setTimeout = () => req;
  process.nextTick(() => req.emit("error", new Error("9Router version lookup is off on Railway")));
  return req;
}

for (const name of ["get", "request"]) {
  const real = https[name];
  https[name] = function (input, ...rest) {
    if (BLOCKED.test(target(input))) return refused();
    return real.call(this, input, ...rest);
  };
}
