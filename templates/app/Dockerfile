FROM node:22.24.0-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build && npm prune --omit=dev
# Runtime stage: plain Alpine + the node binary only. The official node
# image bundles npm/yarn/corepack whose transitive CVEs dominate the
# Trivy report and which the app never needs at runtime.
FROM alpine:3.25.0
WORKDIR /app
ENV NODE_ENV=production
COPY --from=build /usr/local/bin/node /usr/local/bin/node
COPY --from=build /usr/lib/libstdc++.so.6 /usr/lib/libgcc_s.so.1 /usr/lib/
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY --from=build /app/dist-web ./dist-web
COPY package.json ./
USER 1000
EXPOSE 3000
CMD ["node", "dist/server.js"]
