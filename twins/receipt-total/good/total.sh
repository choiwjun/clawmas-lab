#!/bin/sh
# Sum column 3 of rows whose date starts with $2.
awk -F, -v m="$2" 'NR>1 && index($1, m)==1 { s += $3 } END { printf "%.2f\n", s }' "$1"
