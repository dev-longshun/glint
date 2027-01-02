FROM node:22-alpine

WORKDIR /app
COPY package.json package-lock.json* ./
RUN npm ci --omit=dev 2>/dev/null || npm install --omit=dev
COPY src ./src

ENV NODE_ENV=production
ENV PORT=8120
ENV DATA_DIR=/data

USER node
EXPOSE 8120
CMD ["node", "src/index.mjs"]
