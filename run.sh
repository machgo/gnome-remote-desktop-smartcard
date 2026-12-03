#!/bin/bash
docker build \
  --build-arg BASE_IMAGE=ubuntu:26.04 \
  --target artifact \
  --output type=local,dest=./output \
  .
