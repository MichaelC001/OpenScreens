#!/bin/bash
# Text that is new about fifty times a second and fills the terminal it runs
# in: something to see, for measuring how often a change arrives.
shopt -s checkwinsize
count=0
while :; do
    # After a command bash knows how many lines there are now. The desktop
    # may give the terminal its size only once it is there.
    sleep 0.018
    count=$((count + 1))
    screen=$'\033[H'
    for ((row = 1; row < LINES; row++)); do
        printf -v line '%d in row %d the %dth time\033[K\n' \
            $((count * row * 7919 % 99991)) "$row" "$count"
        screen+=$line
    done
    printf '%s' "$screen"
done
