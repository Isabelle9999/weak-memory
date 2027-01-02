# herd7 at the pin; the build context is vendor/herdtools7
FROM ubuntu:24.04@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a
RUN apt-get update && apt-get install -y --no-install-recommends \
    ocaml-nox=4.14.1-1ubuntu1 ocaml-dune=3.14.0-1 ocaml-findlib=1.9.6-1build4 \
    menhir=20231231+ds-1 libmenhir-ocaml-dev=20231231+ds-1 libzarith-ocaml-dev=1.13-2build4 \
    && rm -rf /var/lib/apt/lists/*
COPY . /src
WORKDIR /src
ARG REV
RUN sh ./version-gen.sh /usr/local && sed -i "s/exported/$REV/" Version.ml \
    && dune build --profile release herd/herd.exe \
    && install _build/default/herd/herd.exe /usr/local/bin/herd7 \
    && mkdir -p /usr/local/share/herdtools7 && cp -r herd/libdir /usr/local/share/herdtools7/herd \
    && rm -rf _build
USER 65534:65534
WORKDIR /model
ENTRYPOINT ["herd7"]
