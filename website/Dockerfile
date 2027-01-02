FROM node:24-alpine AS build
WORKDIR /src
COPY LICENSE server.json ./
COPY Logos/ ./Logos/
COPY Packaging/AgentMeter.png ./Packaging/
COPY docs/*.md ./docs/
COPY docs/images/dashboard.png docs/images/compiler-writes.png ./docs/images/
COPY Desktop/screenshots/windows-storage*.png ./Desktop/screenshots/
COPY Phone/docs/iphone-fleet.png Phone/docs/iphone-models.png ./Phone/docs/
COPY website/ ./website/
RUN node website/build.mjs

FROM node:24-alpine
WORKDIR /site
COPY --from=build /src/website/dist ./dist
COPY website/server.mjs website/headers.mjs ./
ENV HOST=0.0.0.0 PORT=8787
USER node
EXPOSE 8787
HEALTHCHECK --interval=30s --start-period=3s --timeout=5s CMD wget -q --spider http://127.0.0.1:8787/ || exit 1
CMD ["node","server.mjs"]
