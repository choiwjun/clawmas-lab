#!/bin/sh
# Print the number of words in a text file.
wc -w < "$1" | tr -d " "
