FROM alpine:3.20
RUN apk add --no-cache curl
ENV API_TOKEN=s3cr3t-t0ken-4711
COPY run.sh /usr/local/bin/run.sh
USER root
CMD ["/usr/local/bin/run.sh"]
