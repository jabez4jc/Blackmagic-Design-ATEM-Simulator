# The website. Built from the repository's root, so it uses the app's own drawing code and screenshots:
#   docker build -f website/Dockerfile .
FROM nginx:1.29-alpine
COPY website/nginx.conf /etc/nginx/conf.d/default.conf
COPY website/index.html website/style.css website/site.js website/icon.png website/social.png /usr/share/nginx/html/
COPY website/fonts /usr/share/nginx/html/fonts
COPY website/demo /usr/share/nginx/html/demo
COPY Sources/Simulation/Web/viewer.js /usr/share/nginx/html/demo/
COPY Screenshots /usr/share/nginx/html/screenshots
HEALTHCHECK --interval=30s --timeout=3s CMD wget -qO /dev/null http://127.0.0.1/ || exit 1
