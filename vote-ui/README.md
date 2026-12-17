# vote-ui

The Next.js 14 front end of QuickBallot. Users pick a poll, cast a vote and view the results.

## API proxy

The browser calls relative paths. The Next.js server forwards them to the backend services:

| Path | Service | Default target |
|------|---------|----------------|
| `/api/polls` and below | vote-api | `http://vote-api:8080` |
| `/api/results` and below | results-api | `http://results-api:8000` |

The targets come from `VOTE_API_INTERNAL_URL` and `RESULTS_API_INTERNAL_URL`. For a production build, the proxy targets are fixed when `next build` runs. Setting the variables when the server starts does not change them. The Dockerfile declares no build arguments for them, so the image uses the defaults.

The home page also fetches the poll list on the server. It reads `VOTE_API_INTERNAL_URL` at runtime.

## Node.js version

The Dockerfile builds and runs the service on Node.js 24 (`node:24-alpine`).

## Run with Docker Compose

From the repository root:

```bash
cp .env.example .env    # then set DB_PASSWORD
docker compose up --build
```

This starts PostgreSQL, vote-api, results-api and vote-ui. Open <http://localhost:3000>.

## Run the development server

Start the two APIs with Docker Compose. This needs the `.env` file described above. From the repository root:

```bash
docker compose up --build -d vote-api results-api
```

Then start vote-ui and point it at the published ports:

```bash
cd vote-ui
npm ci
VOTE_API_INTERNAL_URL=http://localhost:8080 \
RESULTS_API_INTERNAL_URL=http://localhost:8000 \
npm run dev
```

Open <http://localhost:3000>. The default targets are Compose service names, which do not resolve outside the Compose network, so both variables are needed here.

## Health check

`GET /api/health` returns `{"status":"ok"}`. It does not call vote-api or results-api, so it shows only that the Next.js server is responding.
