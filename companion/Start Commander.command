#!/bin/zsh
set -eu
cd "${0:A:h}/.."
exec dist/venv/bin/python -u companion/mac/commander.py serve
