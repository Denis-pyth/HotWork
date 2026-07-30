# Running Hotwork with no local Docker

Everything below runs on free tiers. Total setup time: ~20 minutes.

## 1. Database — Supabase (Postgres + PostGIS)
1. Create a free project at supabase.com.
2. Open the SQL editor and run:
   ```sql
   CREATE EXTENSION IF NOT EXISTS postgis;
   ```
3. Go to Project Settings → Database → Connection string (URI, "Transaction" mode).
   Copy it into `DATABASE_URL` in your `.env`. Keep `?sslmode=require` at the end.

## 2. Cache/queue — Upstash (Redis)
1. Create a free Redis database at upstash.com (choose a region close to
   wherever you deploy the backend).
2. Copy the `rediss://` connection string into `REDIS_URL` in your `.env`.

## 3. Speed test engine — LibreSpeed, deployed without local Docker
You don't need Docker installed locally to run a Docker *image* — Railway
and Render both build/run it on their own servers.
1. On Railway: New Project → "Deploy from Docker Image" → image name
   `adolfintel/speedtest` → set env var `MODE=standalone` → expose port 80.
2. Once deployed, copy the generated public URL — this is what the Flutter
   app hits directly for the actual speed test. It never goes through NestJS.

## 4. Backend — NestJS, deployed without local Docker
1. Push this backend folder to a GitHub repo.
2. On Railway (or Render): New Service → "Deploy from GitHub repo".
   It auto-detects Node.js (via Nixpacks) and runs `npm install && npm run build
   && npm run start:prod` — no Dockerfile required.
3. Set these environment variables in the Railway/Render dashboard:
   `DATABASE_URL`, `REDIS_URL`, `JWT_SECRET`, `CORS_ORIGINS`, `PORT`.
4. Copy the generated public backend URL into your Flutter app's `baseUrl`.

## 5. Local development on your machine
Just install Node.js (no Docker needed) and run:
```bash
npm install
npm run start:dev
```
This connects to the same Supabase/Upstash instances as production, so your
local dev server behaves identically to the deployed one — no environment
drift between "works on my machine" and "works in production."

## 6. CI (GitHub Actions)
No Docker step needed either — the workflow just runs on a hosted Ubuntu
runner:
```yaml
- uses: actions/setup-node@v4
  with: { node-version: 20 }
- run: npm ci
- run: npm run test
- run: npm audit --audit-level=high
```
