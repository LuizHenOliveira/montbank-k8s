FROM node:18-alpine

WORKDIR /frontend

COPY package*.json ./
RUN npm install

COPY . .

ENV PORT=8080
# Com "proxy" no package.json o dev server bloqueia acesso por IP/hostname ("Invalid Host header")
ENV DANGEROUSLY_DISABLE_HOST_CHECK=true
EXPOSE 8080

CMD ["npm", "start"]
