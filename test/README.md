# How to run

To run all tests, including the Go tests, run from repository root:

    sudo -E make check

To run only the integration tests, run from the test directory:

    sudo -E ./main.sh

# Environment variables

Name                             | Default                   | Description
:--                              | :---                      | :----------
`HYPERVE_BACKEND`                  | dir                       | What backend to test against (btrfs, ceph, dir, lvm, zfs, or random)
`HYPERVE_CEPH_CLUSTER`             | ceph                      | The name of the ceph cluster to create osd pools in
`HYPERVE_CEPH_CEPHFS`              | ""                        | Enables the CephFS tests using the specified cephfs filesystem for `cephfs` pools
`HYPERVE_CEPH_CEPHOBJECT_RADOSGW`  | ""                        | Enables the Ceph Object tests using the specified radosgw HTTP endpoint for `cephobject` pools
`HYPERVE_CONCURRENT`               | 0                         | Run concurrency tests, very CPU intensive
`HYPERVE_DEBUG`                    | 0                         | Run hyperved, hyperve and the shell in debug mode (very verbose)
`HYPERVE_INSPECT`                  | 0                         | Don't teardown the test environment on failure
`HYPERVE_LOGS `                    | ""                        | Path to a directory to copy all the HyperVE logs to
`HYPERVE_OFFLINE`                  | 0                         | Skip anything that requires network access
`HYPERVE_SKIP_TESTS`               | ""                        | Space-delimited list of test names to skip
`HYPERVE_TEST_IMAGE`               | "" (busybox test image)   | Path to an image tarball to use instead of the default busybox image
`HYPERVE_TMPFS`                    | 0                         | Sets up a tmpfs for the whole testsuite to run on (fast but needs memory)
`HYPERVE_TRUENAS_DATASET`          | ""                        | The remote TrueNAS dataset that will contain all the `truenas` pools created whilst running tests and is required, and must exist, when using the `truenas` backend.
`HYPERVE_TRUENAS_API_KEY`          | ""                        | If set, will be applied as `truenas.api_key` on `truenas` pools.
`HYPERVE_TRUENAS_CONFIG`           | ""                        | If set, will be applied as `truenas.config` on `truenas` pools.
`HYPERVE_TRUENAS_HOST`             | ""                        | If set, will be applied as `truenas.host` on `truenas` pools.
`HYPERVE_TRUENAS_ALLOW_INSECURE`   | ""                         | If set, will be applied as `truenas.allow_insecure` on `truenas` pools.
`HYPERVE_NIC_SRIOV_PARENT`         | ""                        | Enables SR-IOV NIC tests using the specified parent device
`HYPERVE_IB_PHYSICAL_PARENT`       | ""                        | Enables Infiniband physical tests using the specified parent device
`HYPERVE_IB_SRIOV_PARENT`          | ""                        | Enables Infiniband SR-IOV tests using the specified parent device
`HYPERVE_NIC_BRIDGED_DRIVER`       | ""                        | Specifies bridged NIC driver for tests (either native or openvswitch, defaults to native)
`HYPERVE_REQUIRED_TESTS`           | ""                        | Space-delimited list of test names that must not be skipped if their prerequisites are not met
`HYPERVE_VERBOSE`                  | 0                         | Run hyperved, hyperve and the shell in verbose mode
