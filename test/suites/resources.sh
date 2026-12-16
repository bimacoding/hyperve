test_resources() {
    RES=$(hyperve storage show --resources "hypervetest-$(basename "${HYPERVE_DIR}")")
    echo "${RES}" | grep -q "^space:"

    RES=$(hyperve info --resources)
    echo "${RES}" | grep -q "^CPU"
    echo "${RES}" | grep -q "Cores:"
    echo "${RES}" | grep -q "Threads:"
    echo "${RES}" | grep -q "Free:"
    echo "${RES}" | grep -q "Used:"
    echo "${RES}" | grep -q "Total:"
}
