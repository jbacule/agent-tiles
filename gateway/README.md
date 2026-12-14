# Agent Tiles Gateway

Lets Claude Duet use Agent Tiles on your Mac as a custom connector. It's a Cloudflare Worker on your own account: it serves `https://<gateway>/mcp` with OAuth (a consent page, then GitHub sign-in that only your account can finish) and forwards each tool call over a WebSocket your Mac opens to it. Nothing listens on the Mac.

Only the remote tool set is reachable from here (`list_workspaces`, `list_projects`, `list_tasks`, `get_task`, `wait_for_task`, `start_task`, `continue_task`, `answer_task_permission`, `stop_task`), and only for profiles you turn on in **Agent Tiles › Settings › Claude Duet**.

## Before You Deploy

1. **Pick the address.** The default is `https://agent-tiles-gateway.<your-subdomain>.workers.dev`. Put it in `wrangler.toml` as `GATEWAY_URL` (no trailing slash, no `/mcp`).
2. **Create a GitHub OAuth app** (GitHub › Settings › Developer settings › OAuth Apps › New): homepage `https://<gateway>`, callback `https://<gateway>/callback`. Generate a client secret.
3. **Get your numeric GitHub id:** `gh api user --jq .id`.

## Deploy

```bash
cd gateway
npm install
npx wrangler login
npx wrangler kv namespace create OAUTH_KV      # paste the id into wrangler.toml
npx wrangler secret put GITHUB_CLIENT_ID
npx wrangler secret put GITHUB_CLIENT_SECRET
npx wrangler secret put ALLOWED_GITHUB_ID       # the number from step 3
npx wrangler secret put COOKIE_ENCRYPTION_KEY   # openssl rand -hex 32
npx wrangler secret put MAC_PAIRING_CODE        # openssl rand -hex 16; keep it for the next step
npx wrangler deploy
```

## Connect

1. **Agent Tiles:** Settings › Claude Duet › paste the gateway address and the pairing code › Pair. The status turns green.
2. **Turn on a workspace:** in the same page, switch on Personal first. Leave company profiles off until you've checked what may leave the company's tools.
3. **Claude Duet:** Settings › Connections › Add Custom Connector. Name `Agent Tiles`, address `https://<gateway>/mcp`. Sign in with GitHub when asked.
4. **Try it:** ask Duet to list workspaces, start a small task, wait for it and read the summary.

## Security

- Tokens are issued only after GitHub says the signer is `ALLOWED_GITHUB_ID`, and every `/mcp` call checks it again.
- Dynamic client registration accepts only Claude's callback (`https://claude.ai/api/mcp/auth_callback`, `https://claude.com/...`), so no other app can collect a code for your account. `ALLOW_LOCALHOST_REDIRECTS = "1"` admits MCP Inspector while you test; `EXTRA_REDIRECT_URIS` adds others.
- The Mac link has its own secret (in the Mac's Keychain; the gateway keeps only its SHA-256). Claiming or re-claiming it needs `MAC_PAIRING_CODE`, with at most 10 wrong codes an hour.
- `ANTHROPIC_ONLY = "1"` refuses `/mcp` and `/token` from anywhere but Anthropic's egress range `160.79.104.0/21`. (MCP Inspector won't work while it's on.)
- Push, PR, merge, deploy and cloud commands are blocked inside each remote task on the Mac (Claude Code deny rules plus a guard hook) and can't be approved from Duet.
- Tool results pass through Cloudflare and Claude. They're short and redacted, but a company workspace should only be turned on once the company agrees.

## Test

```bash
npm test     # MCP routing and helpers
npm run dev  # local gateway on http://localhost:8787
```

With `npm run dev`, pass test values with `--var` (for example `--var GATEWAY_URL:http://localhost:8787 --var MAC_PAIRING_CODE:...`). Agent Tiles accepts `http://localhost:8787` as a gateway address for this.

Before adding it to Duet, run MCP Inspector against `https://<gateway>/mcp` (with `ALLOW_LOCALHOST_REDIRECTS = "1"` for the moment): check the 401 and metadata, registration, sign-in, `tools/list` and one `tools/call`. Signing in with another GitHub account must be refused.
