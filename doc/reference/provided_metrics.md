(provided-metrics)=
# Provided metrics

HyperVE provides a number of instance metrics and internal metrics.
See {ref}`metrics` for instructions on how to work with these metrics.

## Instance metrics

The following instance metrics are provided:

```{list-table}
   :header-rows: 1

* - Metric
  - Description
* - `hyperve_boot_time_seconds`
  - Unix timestamp when the guest was booted
* - `hyperve_cpu_effective_total`
  - Total number of effective CPUs
* - `hyperve_cpu_seconds_total{cpu="<cpu>", mode="<mode>"}`
  - Total number of CPU time used (in seconds)
* - `hyperve_disk_read_bytes_total{device="<dev>"}`
  - Total number of bytes read
* - `hyperve_disk_reads_completed_total{device="<dev>"}`
  - Total number of completed reads
* - `hyperve_disk_written_bytes_total{device="<dev>"}`
  - Total number of bytes written
* - `hyperve_disk_writes_completed_total{device="<dev>"}`
  - Total number of completed writes
* - `hyperve_filesystem_avail_bytes{device="<dev>",fstype="<type>"}`
  - Available space (in bytes)
* - `hyperve_filesystem_free_bytes{device="<dev>",fstype="<type>"}`
  - Free space (in bytes)
* - `hyperve_filesystem_size_bytes{device="<dev>",fstype="<type>"}`
  - Size of the file system (in bytes)
* - `hyperve_memory_Active_anon_bytes`
  - Amount of anonymous memory on active LRU list
* - `hyperve_memory_Active_bytes`
  - Amount of memory on active LRU list
* - `hyperve_memory_Active_file_bytes`
  - Amount of file-backed memory on active LRU list
* - `hyperve_memory_Cached_bytes`
  - Amount of cached memory
* - `hyperve_memory_Dirty_bytes`
  - Amount of memory waiting to be written back to the disk
* - `hyperve_memory_HugepagesFree_bytes`
  - Amount of free memory for `hugetlb`
* - `hyperve_memory_HugepagesTotal_bytes`
  - Amount of used memory for `hugetlb`
* - `hyperve_memory_Inactive_anon_bytes`
  - Amount of anonymous memory on inactive LRU list
* - `hyperve_memory_Inactive_bytes`
  - Amount of memory on inactive LRU list
* - `hyperve_memory_Inactive_file_bytes`
  - Amount of file-backed memory on inactive LRU list
* - `hyperve_memory_Mapped_bytes`
  - Amount of mapped memory
* - `hyperve_memory_MemAvailable_bytes`
  - Amount of available memory
* - `hyperve_memory_MemFree_bytes`
  - Amount of free memory
* - `hyperve_memory_MemTotal_bytes`
  - Amount of used memory
* - `hyperve_memory_OOM_kills_total`
  - The number of out-of-memory kills
* - `hyperve_memory_RSS_bytes`
  - Amount of anonymous and swap cache memory
* - `hyperve_memory_Shmem_bytes`
  - Amount of cached file system data that is swap-backed
* - `hyperve_memory_Swap_bytes`
  - Amount of used swap memory
* - `hyperve_memory_Unevictable_bytes`
  - Amount of unevictable memory
* - `hyperve_memory_Writeback_bytes`
  - Amount of memory queued for syncing to disk
* - `hyperve_network_receive_bytes_total{device="<dev>"}`
  - Amount of received bytes on a given interface
* - `hyperve_network_receive_drop_total{device="<dev>"}`
  - Amount of received dropped bytes on a given interface
* - `hyperve_network_receive_errs_total{device="<dev>"}`
  - Amount of received errors on a given interface
* - `hyperve_network_receive_packets_total{device="<dev>"}`
  - Amount of received packets on a given interface
* - `hyperve_network_transmit_bytes_total{device="<dev>"}`
  - Amount of transmitted bytes on a given interface
* - `hyperve_network_transmit_drop_total{device="<dev>"}`
  - Amount of transmitted dropped bytes on a given interface
* - `hyperve_network_transmit_errs_total{device="<dev>"}`
  - Amount of transmitted errors on a given interface
* - `hyperve_network_transmit_packets_total{device="<dev>"}`
  - Amount of transmitted packets on a given interface
* - `hyperve_procs_total`
  - Number of running processes
* - `hyperve_time_seconds`
  - Current time from guest in seconds since epoch
```

## Project metrics

The following project metrics are provided:

```{list-table}
   :header-rows: 1

* - Metric
  - Description
* - `hyperve_project_resources_total{project="<project>",resource="<resource>"}`
  - Current count of resources in a project
* - `hyperve_project_limit{project="<project>",resource="<resource>"}`
  - Configured limit for a resource in a project (-1 if unlimited)
* - `hyperve_project_usage{project="<project>",resource="<resource>"}`
  - Current usage of a limited resource in a project
```

## Internal metrics

The following internal metrics are provided:

```{list-table}
   :header-rows: 1

* - Metric
  - Description
* - `hyperve_cluster_member{member="<member>",architecture="<arch>",failure_domain="<domain>"}`
  - Information about a cluster member (always `1`)
* - `hyperve_cluster_member_group{member="<member>",group="<group>"}`
  - Set to `1` for every cluster group the member belongs to
* - `hyperve_cluster_member_role{member="<member>",role="<role>"}`
  - Set to `1` for every role the cluster member holds
* - `hyperve_cluster_member_status{member="<member>",status="<status>"}`
  - Whether the cluster member is in the given status (`1` or `0`)
* - `hyperve_go_alloc_bytes_total`
  - Total number of bytes allocated (even if freed)
* - `hyperve_go_alloc_bytes`
  - Number of bytes allocated and still in use
* - `hyperve_go_buck_hash_sys_bytes`
  - Number of bytes used by the profiling bucket hash table
* - `hyperve_go_frees_total`
  - Total number of frees
* - `hyperve_go_gc_sys_bytes`
  - Number of bytes used for garbage collection system metadata
* - `hyperve_go_goroutines`
  - Number of goroutines that currently exist
* - `hyperve_go_heap_alloc_bytes`
  - Number of heap bytes allocated and still in use
* - `hyperve_go_heap_idle_bytes`
  - Number of heap bytes waiting to be used
* - `hyperve_go_heap_inuse_bytes`
  - Number of heap bytes that are in use
* - `hyperve_go_heap_objects`
  - Number of allocated objects
* - `hyperve_go_heap_released_bytes`
  - Number of heap bytes released to OS
* - `hyperve_go_heap_sys_bytes`
  - Number of heap bytes obtained from system
* - `hyperve_go_lookups_total`
  - Total number of pointer lookups
* - `hyperve_go_mallocs_total`
  - Total number of `mallocs`
* - `hyperve_go_mcache_inuse_bytes`
  - Number of bytes in use by `mcache` structures
* - `hyperve_go_mcache_sys_bytes`
  - Number of bytes used for `mcache` structures obtained from system
* - `hyperve_go_mspan_inuse_bytes`
  - Number of bytes in use by `mspan` structures
* - `hyperve_go_mspan_sys_bytes`
  - Number of bytes used for `mspan` structures obtained from system
* - `hyperve_go_next_gc_bytes`
  - Number of heap bytes when next garbage collection will take place
* - `hyperve_go_other_sys_bytes`
  - Number of bytes used for other system allocations
* - `hyperve_go_stack_inuse_bytes`
  - Number of bytes in use by the stack allocator
* - `hyperve_go_stack_sys_bytes`
  - Number of bytes obtained from system for stack allocator
* - `hyperve_go_sys_bytes`
  - Number of bytes obtained from system
* - `hyperve_operations_total`
  - Number of running operations
* - `hyperve_storage_pool_size_bytes{pool="<pool>",driver="<driver>"}`
  - Total space of the storage pool (in bytes)
* - `hyperve_storage_pool_used_bytes{pool="<pool>",driver="<driver>"}`
  - Used space of the storage pool (in bytes)
* - `hyperve_uptime_seconds`
  - Daemon uptime (in seconds)
* - `hyperve_warnings_total`
  - Number of active warnings
```
