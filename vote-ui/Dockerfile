# ── Stage 1: dependencies ────────────────────────────────────
FROM node:24-alpine AS deps

WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --quiet

# ── Stage 2: build ──────────────────────────────────────────
FROM node:24-alpine AS builder

WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY . .

ENV NEXT_TELEMETRY_DISABLED=1

RUN npm run build

# ── Stage 3: runtime ─────────────────────────────────────────
FROM node:24-alpine AS runtime

WORKDIR /app

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1

# OS fix for busybox that node:24-alpine does not include yet. Remove this step
# once the base image has it.
RUN apk upgrade --no-cache busybox busybox-binsh ssl_client

# Create non-root user with fixed ids; the Kubernetes manifest uses the same numbers
RUN addgroup -S -g 10001 appgroup && adduser -S -u 10001 -G appgroup appuser

# Copy only what Next.js needs to run
COPY --from=builder /app/public ./public
COPY --from=builder /app/.next/standalone ./
COPY --from=builder /app/.next/static ./.next/static

USER appuser

EXPOSE 3000

CMD ["node", "server.js"]