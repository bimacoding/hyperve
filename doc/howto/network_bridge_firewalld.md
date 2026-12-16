(network-bridge-firewall)=
# How to configure your firewall

Linux firewalls are based on `netfilter`.
HyperVE uses the same subsystem, which can lead to connectivity issues.

If you run a firewall on your system, you might need to configure it to allow network traffic between the managed HyperVE bridge and the host.
Otherwise, some network functionality (DHCP, DNS and external network access) might not work as expected.

You might also see conflicts between the rules defined by your firewall (or another application) and the firewall rules that HyperVE adds.
For example, your firewall might erase HyperVE rules if it is started after the HyperVE daemon, which might interrupt network connectivity to the instance.

## `nftables`

HyperVE uses `nftables` to manage its `netfilter` rules. It places its rules in their own `nftables` namespace to keep them separated from rules added by other applications.
However, if a packet is blocked in one namespace, it is not possible for another namespace to allow it.
Therefore, rules in one namespace can still affect rules in another namespace, and firewall applications can still impact HyperVE network functionality.

## Use HyperVE' firewall

By default, managed HyperVE bridges add firewall rules to ensure full functionality.
If you do not run another firewall on your system, you can let HyperVE manage its firewall rules.

To enable or disable this behavior, use the `ipv4.firewall` or `ipv6.firewall` {ref}`configuration options <network-bridge-options>`.

## Use another firewall

Firewall rules added by other applications might interfere with the firewall rules that HyperVE adds.
Therefore, if you use another firewall, you should disable HyperVE' firewall rules.
You must also configure your firewall to allow network traffic between the instances and the HyperVE bridge, so that the HyperVE instances can access the DHCP and DNS server that HyperVE runs on the host.

See the following sections for instructions on how to disable HyperVE' firewall rules and how to properly configure `firewalld` and UFW, respectively.

### Disable HyperVE' firewall rules

Run the following commands to prevent HyperVE from setting firewall rules for a specific network bridge (for example, `hypervebr0`):

    hyperve network set <network_bridge> ipv6.firewall=false
    hyperve network set <network_bridge> ipv4.firewall=false

### `firewalld`: Add the bridge to the trusted zone

To allow traffic to and from the HyperVE bridge in `firewalld`, add the bridge interface to the `trusted` zone.
To do this permanently (so that it persists after a reboot), run the following commands:

    sudo firewall-cmd --zone=trusted --change-interface=<network_bridge> --permanent
    sudo firewall-cmd --reload

For example:

    sudo firewall-cmd --zone=trusted --change-interface=hypervebr0 --permanent
    sudo firewall-cmd --reload

```{note}
On systems using NetworkManager, `firewalld` stores the zone in a NetworkManager connection profile for the bridge.
NetworkManager then applies that profile on every boot and overrides part of the bridge configuration set by HyperVE, which can leave instances without network connectivity.

To avoid this, have NetworkManager ignore the bridge before running the commands above:

    printf '[keyfile]\nunmanaged-devices=interface-name:hypervebr0\n' | sudo tee /etc/NetworkManager/conf.d/99-hyperve.conf
    sudo systemctl reload NetworkManager
```

```{warning}
<!-- Include start warning -->
The commands given above show a simple example configuration.
Depending on your use case, you might need more advanced rules and the example configuration might inadvertently introduce a security risk.
<!-- Include end warning -->
```

### UFW: Add rules for the bridge

If UFW has a rule to drop all unrecognized traffic, it blocks the traffic to and from the HyperVE bridge.
In this case, you must add rules to allow traffic to and from the bridge, as well as allowing traffic forwarded to it.

To do so, run the following commands:

    sudo ufw allow in on <network_bridge>
    sudo ufw route allow in on <network_bridge>
    sudo ufw route allow out on <network_bridge>

For example:

    sudo ufw allow in on hypervebr0
    sudo ufw route allow in on hypervebr0
    sudo ufw route allow out on hypervebr0

````{warning}
% Repeat warning from above
```{include} network_bridge_firewalld.md
    :start-after: <!-- Include start warning -->
    :end-before: <!-- Include end warning -->
```

Here's an example for more restrictive firewall rules that limit access from the guests to the host to only DHCP and DNS and allow all outbound connections:

```
# allow the guest to get an IP from the HyperVE host
sudo ufw allow in on hypervebr0 to any port 67 proto udp
sudo ufw allow in on hypervebr0 to any port 547 proto udp

# allow the guest to resolve host names from the HyperVE host
sudo ufw allow in on hypervebr0 to any port 53

# allow the guest to have access to outbound connections
CIDR4="$(hyperve network get hypervebr0 ipv4.address | sed 's|\.[0-9]\+/|.0/|')"
CIDR6="$(hyperve network get hypervebr0 ipv6.address | sed 's|:[0-9]\+/|:/|')"
sudo ufw route allow in on hypervebr0 from "${CIDR4}"
sudo ufw route allow in on hypervebr0 from "${CIDR6}"
```
````

(network-hyperve-docker)=
## Prevent connectivity issues with HyperVE and Docker

Running HyperVE and Docker on the same host can cause connectivity issues.
A common reason for these issues is that Docker sets the global FORWARD policy to `drop`, which prevents HyperVE from forwarding traffic and thus causes the instances to lose network connectivity.
See [Docker on a router](https://docs.docker.com/engine/network/packet-filtering-firewalls/#docker-on-a-router) for detailed information.

There are different ways of working around this problem:

Uninstall Docker
: The easiest way to prevent such issues is to uninstall Docker from the system that runs HyperVE and restart the system.
  You can run Docker inside an HyperVE container or virtual machine instead.

Preventing Docker from dropping traffic
: Most issues with Docker networking come from it dropping all traffic that it doesn't directly manage.
  This behavior can be changed through the `ip-forward-no-drop` Docker configuration option in `daemon.json`.
  Setting the option to `true` may be sufficient to allow both HyperVE and Docker to operate on the same system.

Enable IPv4 forwarding
: If uninstalling or reconfiguring Docker is not an option, enabling IPv4 forwarding before the Docker service starts will prevent Docker from modifying the global FORWARD policy.
  HyperVE bridge networks enable this setting normally.
  However, if HyperVE starts after Docker, then Docker will already have modified the global FORWARD policy.

  To enable IPv4 forwarding before Docker starts, ensure that the following `sysctl` setting is enabled:

      net.ipv4.conf.all.forwarding=1

  ```{important}
  You must make this setting persistent across host reboots.

  One way of doing this is to add a file to the `/etc/sysctl.d/` directory using the following commands:

      echo "net.ipv4.conf.all.forwarding=1" > /etc/sysctl.d/99-forwarding.conf
      systemctl restart systemd-sysctl

  ```

Allow egress network traffic flows
: If you do not want the Docker container ports to be potentially reachable from any machine on your local network, you can apply a more complex solution provided by Docker.

  Use the following commands to explicitly allow egress network traffic flows from your HyperVE managed bridge interface:

      iptables -I DOCKER-USER -i <network_bridge> -j ACCEPT
      iptables -I DOCKER-USER -o <network_bridge> -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

  For example, if your HyperVE managed bridge is called `hypervebr0`, you can allow egress traffic to flow using the following commands:

      iptables -I DOCKER-USER -i hypervebr0 -j ACCEPT
      iptables -I DOCKER-USER -o hypervebr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

  Or the equivalent `nft` commands:

      nft insert rule ip filter DOCKER-USER iifname hypervebr0 counter accept
      nft insert rule ip filter DOCKER-USER oifname hypervebr0 ct state related,established counter accept

  ```{important}
  You  must make these firewall rules persistent across host reboots.
  How to do this depends on your Linux distribution.
  ```
