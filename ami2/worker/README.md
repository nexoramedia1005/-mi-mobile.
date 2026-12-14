# AMI 2.0 — YandexGPT backend

This Worker keeps the Yandex API key off GitHub Pages and the browser.

## Required one-time setup

1. Create a Cloudflare account and install Node.js LTS on a computer.
2. Open a terminal in this folder: `ami2/worker`.
3. Install Wrangler: `npm install -g wrangler`.
4. Sign in: `npx wrangler login`.
5. Create the usage-limit KV namespace:
   `npx wrangler kv namespace create AMI_USAGE`
6. Copy the returned namespace ID into `wrangler.toml`, replacing `REPLACE_WITH_KV_NAMESPACE_ID`.
7. Set the Yandex Cloud secrets (never put them in the website or GitHub source):
   - `npx wrangler secret put YANDEX_API_KEY`
   - `npx wrangler secret put YANDEX_FOLDER_ID`
8. Deploy:
   `npx wrangler deploy`
9. Copy the deployed Worker URL (for example `https://ami-yandex-gpt.<account>.workers.dev`).
10. Open AMI → Настройки → YandexGPT, paste the Worker URL, save, then test connection.

## Yandex AI Studio

Create a service-account API key with text-generation permissions and copy the folder ID. The key is stored as a Cloudflare secret. Do not send it in chat and do not paste it into the AMI settings.

Model: YandexGPT Pro 5.1. Requests are billed by tokens according to the current Yandex AI Studio price list. The Worker limits combined generation and assistant questions to 10 requests per IP and 20 requests globally per UTC day. This is a basic usage guard, not an account-wide spending guarantee.

The Worker exposes:
- `POST /generate` — create a listing title, description and keywords.
- `POST /ask` — answer questions using the current AMI evidence summary only.
- `GET /health` — check whether the Worker secrets and KV binding are configured.

## Security notes

- CORS is restricted to `https://nexoramedia1005.github.io`.
- API key and folder ID are server-side secrets.
- Request fields and comparable listing sample are length-limited.
- Only public listing titles/prices are sent as comparison context.
- The model is instructed not to invent item specifications, condition, warranty, accessories or delivery.
- The Worker does not publish to Avito. The user reviews the generated text and posts manually.

If you change the GitHub Pages origin, update `ALLOWED_ORIGIN` in `wrangler.toml` and redeploy.
