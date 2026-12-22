#!/bin/sh
# Стенд встреч (вариант ASR-1 «max»): настоящий fluidaudiocli с добавкой аргументов
# из MOSTIK_BENCH_FLUID_EXTRA к команде `process`. В продукт не входит.
real="$MOSTIK_BENCH_FLUID_REAL"
if [ -z "$real" ]; then
    echo "MOSTIK_BENCH_FLUID_REAL не задан" >&2
    exit 2
fi
if [ "$1" = "process" ] && [ -n "$MOSTIK_BENCH_FLUID_EXTRA" ]; then
    # shellcheck disable=SC2086
    exec "$real" "$@" $MOSTIK_BENCH_FLUID_EXTRA
fi
exec "$real" "$@"
