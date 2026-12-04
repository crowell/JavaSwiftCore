#!/bin/sh
exec /usr/bin/timeout -k 2 10 /System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc --useJIT=false "$@"
