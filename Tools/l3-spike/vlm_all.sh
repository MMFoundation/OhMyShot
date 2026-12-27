#!/bin/zsh
# vlm_all.sh NAME: one VLM conversion's text, table, and formula runs, each inside `energy`, then their scores.
# NAME is a folder under $L3/mlx (paddle-16, glm-8, ...); results go to $L3/out/vlm/NAME/report.txt.
# $L3 holds venv/, mlx/, the compiled energy tool, and corpus/ (bench/, tables/, and the formula renders).
set -eu
exec "$L3/venv/bin/python" -I "${0:A:h}/mlx_runs.py" vlm "$1"
