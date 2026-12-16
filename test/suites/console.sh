test_console() {
    echo "==> API extension console"

    ensure_import_testimage

    hyperve init testimage cons1

    hyperve start cons1

    # Make sure there's something in the console ringbuffer.
    echo 'some content' | hyperve exec cons1 -- tee /dev/console
    echo 'some more content' | hyperve exec cons1 -- tee /dev/console

    # Retrieve the ringbuffer contents.
    hyperve console cons1 --show-log | grep 'some content'

    hyperve stop --force cons1

    # Retrieve on-disk representation of the console ringbuffer.
    hyperve console cons1 --show-log | grep 'some more content'

    hyperve delete --force cons1
}
