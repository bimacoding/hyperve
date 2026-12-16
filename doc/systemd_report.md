(systemd-report)=
# Report local HyperVE health to systemd

On systems running systemd v260 or later, HyperVE publishes a small set of local health metrics to systemd.

Reporting is enabled automatically when the host's systemd provides `systemd-report`.

View the current report with:

```bash
systemd-report metrics org.linuxcontainers.HyperVE
```

View metric descriptions with:

```bash
systemd-report describe org.linuxcontainers.HyperVE
```

The systemd report is independent of the `/1.0/metrics` endpoint and its network configuration. Unlike the Prometheus metrics endpoint, it reports a small snapshot of the operational health of HyperVE rather than per-instance resource usage.

The following metrics are reported:

* `databaseReadAvailable`
  Is `1` when HyperVE can successfully perform a read-only database query and `0` otherwise. This does not verify database writes.

* `instanceTypeAvailable`
  Reports the result of the cached HyperVE support probe for each instance type. It does not attempt to start an instance.

* `unresolvedWarnings`
  Reports the number of new and acknowledged warnings associated with the local node. It counts warning records rather than recurrence counts. Resolved and cluster-wide warnings are excluded.

  If the database cannot be read, this metric is omitted rather than reported as `0`.

Systemd itself reports whether the HyperVE service is running. HyperVE therefore does not attempt to report whether its own daemon is stopped or unresponsive.

To investigate reported warnings, use:

```bash
hyperve warning list --all
```

Also check the HyperVE daemon logs for additional context.

The report socket is available at:

```text
/run/systemd/report/org.linuxcontainers.HyperVE
```

It is accessible to local users.
