#!/bin/bash

APP_NAME="FloatingChat"
LOG_FILE="/tmp/floatingchat.log"

find_executable() {
    find ".build" -type f -name "$APP_NAME" -path "*/debug/*" ! -path "*.dSYM/*" -perm -111 2>/dev/null | head -1
}

build() {
    echo "Building $APP_NAME..."
    swift build
}

run() {
    echo "Running $APP_NAME..."
    pkill -f "$APP_NAME" 2>/dev/null || true
    sleep 0.3

    APP_PATH=$(find_executable)
    if [ -n "$APP_PATH" ]; then
        nohup "$APP_PATH" > "$LOG_FILE" 2>&1 &
        echo "$APP_NAME started (PID $!)"
        echo "Logs: $LOG_FILE"
    else
        echo "Error: executable not found. Run './run.sh build' first."
        exit 1
    fi
}

case "$1" in
    build)
        build
        ;;
    run)
        run
        ;;
    br|build-run)
        build && run
        ;;
    *)
        echo "Usage: ./run.sh [build|run|br]"
        echo "  build     - Build the project"
        echo "  run       - Run the app (kills existing instance)"
        echo "  br        - Build and run"
        exit 1
        ;;
esac
