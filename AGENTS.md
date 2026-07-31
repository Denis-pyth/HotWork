# Hotwork — Agent build brief
*This is the canonical, current version. If any earlier chat message conflicts
with this file, this file wins.*

## Context
Hotwork is a crowdsourced network-quality app for Nigeria (launching in Ile-Ife).
Users run a one-tap speed test; results are tagged with carrier, network type,
and coarse location; the backend aggregates these into "best network right here,"
shown as a territory-style map (solid colored zones per winning carrier — think
gang-turf coloring in GTA, not a soft heatmap gradient). Premium tier adds
real-time dead-zone alerts and history.

Do not redesign the architecture below. If you believe a decision here is wrong,
stop and ask — don't silently substitute your own stack.

`backend/` and `app/` in this repo already contain a working skeleton for
several pieces below (auth is not yet built). Read the existing code before
writing new code — extend it, don't restructure it.

## Locked tech stack
- Frontend: Flutter. Android is the primary, fully-featured target (signal
  strength + multi-SIM/eSIM info are only reliably readable there). iOS and
  Flutter web/desktop are secondary targets: speed test + map viewing only,
  no signal/SIM auto-tagging.
- State management: Riverpod.
- Maps: `flutter_map` + OpenStreetMap tiles by default — no API key or
  billing account required, which matters given the deadline. Google Maps
  (`google_maps_flutter`) is a later swap-in once a billing account exists;
  the tile pipeline and polygon data are provider-agnostic, so switching
  later only touches the map widget, nothing in the backend.
- Backend: NestJS (TypeScript), modular — one module per domain (Auth, SpeedTest,
  Readings, Ranking, Subscription, Notification, ChannelBonding).
- Database: PostgreSQL + PostGIS extension (hosted on Supabase — no local
  Docker, see backend/SETUP_NO_DOCKER.md). Redis for caching, rate limiting,
  and the tile cache (hosted on Upstash).
- Speed test engine: self-hosted LibreSpeed (Node backend), deployed as a
  Docker image on Railway — no local Docker needed to deploy it. The Flutter
  app hits it DIRECTLY; NestJS only hands out its URL via GET /api/speedtest/config.
  Never proxy the actual test payload through the API.
- Payments: Paystack (₦500–₦1,000/month recurring).
- OTP/SMS: Termii or equivalent Nigeria-focused provider.
- Push: Firebase Cloud Messaging.
- No local Docker anywhere in the dev loop. `npm run start:dev` connects
  straight to the cloud Postgres/Redis instances — see backend/SETUP_NO_DOCKER.md.

## Feature scope — build all three phases

### Phase 1 (MVP)
- One-tap speed test (down/up/ping/jitter) via self-hosted LibreSpeed.
- Auto-tag each result with carrier, network generation, coarse geohash
  (~150m grid — never store raw precise GPS long-term — see
  readings.service.ts, already implemented), timestamp.
- Auth (phone+OTP or email+password), subscription paywall (Paystack).

### Map UI — build now, this is part of Phase 1 lookup, not a later phase
- Territory-style map: solid, semi-transparent colored polygons, one color
  per carrier, covering the grid cell it won. Not a blurry heatmap.
- **Never compute this live per user pan.** A scheduled job
  (`TileService.recomputeTiles`, already implemented, runs every 10 min)
  pre-bakes the winning carrier per geohash cell into Redis at three
  precisions matched to zoom bands (5/6/7 — city/district/street). The map
  only ever reads from that Redis cache via GET /api/ranking/tiles, filtered
  to the current viewport. This is what makes it scale: a thousand people
  looking at the same neighborhood all hit the same cache entry, not the
  database.
- A cell only gets a color if it has at least `MIN_SAMPLES_PER_CELL` (3)
  readings — don't let one lucky/unlucky test flip a whole zone's color.
- Flutter side (`app/lib/features/map/`, already implemented with
  `flutter_map` + OpenStreetMap tiles): debounce map events (300ms) before
  refetching tiles; render each tile as a `Polygon`; tapping shows carrier,
  avg download, and sample count. OSM's tile usage policy requires the
  `userAgentPackageName` on the TileLayer and visible attribution — both
  already in the code, don't remove them.
- Manual switch nudge: recommend a SIM, then deep-link to the OS's native
  SIM/data settings screen for a one-tap manual switch. Do NOT attempt silent
  programmatic SIM switching here — see Phase 3 for where that belongs.
- Google Maps is NOT required to ship this. If/when a Google Cloud billing
  account exists, swapping the TileLayer's urlTemplate (or switching to
  `google_maps_flutter`) is a self-contained frontend change — restrict any
  key by Android package name + SHA-1 fingerprint before shipping it, and
  never commit it to the repo.

### Phase 2 — build now
- Real-time push alerts when a user enters a geo-cell with a known weak signal
  for their carrier (FCM, triggered by a background job comparing current
  location to the tile cache).
- Personal history/analytics screen: per-user reliability trend over time.
- Community outage reporting: authenticated users can flag "network down here";
  weight/decay these reports over time so stale reports stop affecting rankings.
- Route-based prediction: given a sequence of recent locations, predict the
  next geo-cell's likely best network from historical data. Ship a simple
  version first (nearest-cell lookup along projected path).

### Phase 3 — experimental, feature-flagged, be honest about limits
- Channel bonding (Speedify-style) via Android VpnService + a relay server.
  Timebox it; ship behind a flag defaulted OFF; don't destabilize the rest of
  the app chasing it.
- Deeper automatic SIM switching via SubscriptionManager APIs — only
  functional with carrier privileges or root (detect and gate accordingly).
  Falls back to the Phase 1 deep-link nudge on a normal phone. Show the
  honest capability state in the UI, never claim automation the device
  can't actually do.

## Security requirements — hard gate, not optional
- class-validator/class-transformer DTOs on every NestJS endpoint (see
  existing modules for the pattern).
- Helmet, strict CORS allowlist, @nestjs/throttler rate limiting on both
  read and write endpoints — the tile/ranking data is scrapeable.
- JWT short-lived access token + rotating refresh token; store client-side
  only in flutter_secure_storage.
- Argon2id for any password hashing.
- HTTPS/TLS everywhere, HSTS on.
- TypeORM parameterized queries only — the raw SQL already in the codebase
  (readings/tile services) uses parameter placeholders; follow that pattern,
  never string-concatenate SQL.
- Geohash location data before storage (already implemented — don't undo it).
- All secrets via environment variables — never committed. This includes the
  Google Maps API key.
- npm audit as a CI step; fail the build on high/critical vulns.
- Explicit consent flow before first location read; a working data-deletion
  endpoint (Nigeria Data Protection Act compliance).

## Scalability requirements — hard gate
- Stateless NestJS instances.
- Tile reads must only ever hit Redis, never Postgres (see Map UI section).
- BullMQ (or the existing @Cron pattern in TileService) for anything that
  would otherwise recompute synchronously on the request path.
- GIST index on the geospatial column (already on the entity); composite
  index on (carrier, createdAt).

## Testing requirements — hard gate
- Backend: Jest unit tests per module, Supertest integration tests for every
  endpoint (see test/readings.e2e-spec.ts for the pattern — happy path +
  failure case), including a test that hits GET /api/ranking/tiles with a
  populated Redis fixture.
- Frontend: Flutter widget tests for every screen, one integration_test flow
  covering "run a speed test → see it tagged → see it appear as a colored
  polygon on the map."
- CI (GitHub Actions): lint + test + npm audit on every push.
- Before declaring any feature done, actually run it and show the result.

## Frontend/UX requirements
- One consistent design system: shared color tokens (see kCarrierColors as
  the pattern), spacing, typography.
- Every screen needs a loading state, an error state, and an empty state.
- Accessibility basics: contrast, tappable target sizes, screen reader labels.

## How to work
1. Read this file and the existing backend/app code fully before writing code.
2. Produce a phased task list and show it to me before executing.
3. Work phase by phase, verifying each (tests passing, app actually running)
   before moving on.
4. If a requirement conflicts with something technically impossible, stop and
   say so rather than faking the capability in the UI.
5. Ask before any architecture change outside what's specified above.
