#!/bin/zsh
# uocr_all.sh NAME: Unlimited-OCR 2's text, table, formula, whole-screen, and tall-page runs, each inside `energy`, then
# their scores. NAME is a folder under $L3/models (uocr2-8, ...); results go to $L3/out/uocr/NAME/report.txt.
# $L3 holds venv-uocr/ (mlx-vlm 0.7.11), models/, the compiled energy tool, and corpus/ (bench/, tables/, screens/,
# and the formula renders). The tall page is read whole, and cut into bands as a document of several pages.
set -eu
exec "$L3/venv-uocr/bin/python" -I "${0:A:h}/mlx_runs.py" uocr "$1"
