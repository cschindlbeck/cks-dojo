FROM ubuntu:22.04
RUN apt-get update && apt-get install -y curl vim git python3 build-essential
COPY app.sh /usr/local/bin/app.sh
CMD ["/usr/local/bin/app.sh"]
