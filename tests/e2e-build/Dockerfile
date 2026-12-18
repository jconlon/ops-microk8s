FROM alpine:latest
# Kaniko caches RUN layers, not FROM: this one lets `ops ci build-e2e` check the
# layer cache (#150).
RUN echo kaniko-cache-check > /kaniko-cache-check
