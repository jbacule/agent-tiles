import assert from "node:assert/strict";
import { test } from "node:test";
import { allowedRedirect, handleMcpBody, inCidr, safeEqual } from "../src/mcp.js";

const tools = [{ name: "list_workspaces" }, { name: "start_task" }];
const cache = { tools, instructions: "Use the task tools.", version: "0.1.0" };

function ctx(overrides = {}) {
  return { cache, online: true, forward: async () => null, ...overrides };
}

const call = (id, method, params = {}) => JSON.stringify({ jsonrpc: "2.0", id, method, params });

test("initialize and tools/list come from the cache, even with the Mac offline", async () => {
  const init = await handleMcpBody(call(1, "initialize", { protocolVersion: "2025-06-18" }), ctx({ online: false }));
  assert.equal(init.status, 200);
  const result = JSON.parse(init.body).result;
  assert.equal(result.serverInfo.name, "agent-tiles");
  assert.equal(result.protocolVersion, "2025-06-18");
  assert.equal(result.instructions, "Use the task tools.");

  const list = await handleMcpBody(call(2, "tools/list"), ctx({ online: false }));
  assert.deepEqual(JSON.parse(list.body).result.tools, tools);
});

test("unknown protocol versions get a supported one", async () => {
  const init = await handleMcpBody(call(1, "initialize", { protocolVersion: "1999-01-01" }), ctx());
  assert.equal(JSON.parse(init.body).result.protocolVersion, "2025-06-18");
});

test("no cache yet: an empty tool list and a hint", async () => {
  const list = await handleMcpBody(call(1, "tools/list"), ctx({ cache: null }));
  assert.deepEqual(JSON.parse(list.body).result.tools, []);
  const init = await handleMcpBody(call(2, "initialize"), ctx({ cache: null }));
  assert.match(JSON.parse(init.body).result.instructions, /pair it/);
});

test("tool calls go to the Mac and keep the caller's id", async () => {
  let sent;
  const reply = await handleMcpBody(
    call(7, "tools/call", { name: "list_workspaces", arguments: {} }),
    ctx({
      forward: async (line) => {
        sent = JSON.parse(line);
        return JSON.stringify({ jsonrpc: "2.0", id: 999, result: { content: [{ type: "text", text: "1 workspace" }] } });
      },
    }),
  );
  assert.equal(sent.params.name, "list_workspaces");
  const body = JSON.parse(reply.body);
  assert.equal(body.id, 7);
  assert.equal(body.result.content[0].text, "1 workspace");
});

test("tool calls with the Mac offline are tool errors named mac_offline", async () => {
  const reply = await handleMcpBody(call(3, "tools/call", { name: "list_tasks" }), ctx({ online: false }));
  const body = JSON.parse(reply.body);
  assert.equal(body.result.isError, true);
  assert.match(body.result.content[0].text, /^mac_offline:/);
});

test("a timeout is reported, not thrown", async () => {
  const reply = await handleMcpBody(
    call(4, "tools/call", { name: "wait_for_task" }),
    ctx({ forward: async () => { const e = new Error("timeout"); e.code = "timeout"; throw e; } }),
  );
  assert.match(JSON.parse(reply.body).result.content[0].text, /didn't answer in time/);
});

test("notifications get 202 and no body", async () => {
  const reply = await handleMcpBody(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }), ctx());
  assert.equal(reply.status, 202);
  assert.equal(reply.body, undefined);
});

test("batches answer each request", async () => {
  const body = JSON.stringify([
    { jsonrpc: "2.0", id: 1, method: "ping" },
    { jsonrpc: "2.0", method: "notifications/initialized" },
    { jsonrpc: "2.0", id: 2, method: "tools/list" },
  ]);
  const reply = JSON.parse((await handleMcpBody(body, ctx())).body);
  assert.equal(reply.length, 2);
  assert.deepEqual(reply.map((r) => r.id), [1, 2]);
});

test("bad JSON is a parse error", async () => {
  const reply = await handleMcpBody("{nope", ctx());
  assert.equal(reply.status, 400);
  assert.equal(JSON.parse(reply.body).error.code, -32700);
});

test("only Claude's callback may register by default", () => {
  assert.equal(allowedRedirect("https://claude.ai/api/mcp/auth_callback", {}), true);
  assert.equal(allowedRedirect("https://evil.example/callback", {}), false);
  assert.equal(allowedRedirect("http://localhost:6274/oauth/callback", {}), false);
  assert.equal(allowedRedirect("http://localhost:6274/oauth/callback", { ALLOW_LOCALHOST_REDIRECTS: "1" }), true);
  assert.equal(allowedRedirect("https://x.test/cb", { EXTRA_REDIRECT_URIS: "https://x.test/cb, https://y.test/cb" }), true);
});

test("Anthropic's egress range", () => {
  assert.equal(inCidr("160.79.104.1", "160.79.104.0/21"), true);
  assert.equal(inCidr("160.79.111.254", "160.79.104.0/21"), true);
  assert.equal(inCidr("160.79.112.1", "160.79.104.0/21"), false);
  assert.equal(inCidr("2001:db8::1", "160.79.104.0/21"), false);
  assert.equal(inCidr("", "160.79.104.0/21"), false);
});

test("safeEqual", () => {
  assert.equal(safeEqual("abc", "abc"), true);
  assert.equal(safeEqual("abc", "abd"), false);
  assert.equal(safeEqual("abc", "abcd"), false);
});
