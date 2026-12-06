#!/usr/bin/env bash
# Compile LaTeX/TikZ/PGFPlots figure sources into docs/figures/*.svg and PNGs
# for visual inspection in figures/build/.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

mkdir -p figures/build docs/figures

for tool in pdflatex pdftocairo; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "missing required tool: $tool" >&2
		exit 1
	}
done

render_one() {
	local src=$1 out_name=$2
	local base
	base=$(basename "$src" .tex)
	pdflatex -interaction=nonstopmode -halt-on-error \
		-output-directory=figures/build "$src" >/dev/null
	pdftocairo -svg "figures/build/$base.pdf" "docs/figures/$out_name.svg"
	if command -v pdftoppm >/dev/null 2>&1; then
		pdftoppm -png -r 300 -singlefile "figures/build/$base.pdf" "figures/build/$out_name"
	fi
	echo "rendered docs/figures/$out_name.svg"
}

render_one figures/fig_problem.tex problem
render_one figures/fig_mechanism.tex mechanism
render_one figures/fig_results.tex results
render_one figures/fig_trace.tex trace
