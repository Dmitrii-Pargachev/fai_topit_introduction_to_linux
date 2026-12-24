FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends nano iputils-ping \
    && rm -rf /var/lib/apt/lists/*
CMD ["/bin/bash"]
