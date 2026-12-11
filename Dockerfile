FROM nginx:1.27-alpine

ARG APP_VERSION=dev
RUN echo "${APP_VERSION}" > /usr/share/nginx/html/version.txt

COPY site/ /usr/share/nginx/html/

EXPOSE 80
