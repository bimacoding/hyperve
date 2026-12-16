# Third party tools and integrations
Below are a list of common operations tools which feature HyperVE support, either natively or through a plugin.

## Terraform / OpenTofu
[Terraform](https://developer.hashicorp.com/terraform) and [OpenTofu](https://opentofu.org) are infrastructure as code tools which focus on creating the infrastructure itself.
For HyperVE, this means the ability to create projects, profiles, networks, storage volumes and of course instances.

In most cases, one will then use Ansible to deploy the workloads
themselves once the instances and everything else they need as been put in place.

The integration with HyperVE is done through a [dedicated provider](https://github.com/bimacoding/terraform-provider-incus).

## Ansible
[Ansible](https://www.ansible.com) is an infrastructure as code tool with particular focus on software provisioning and configuration management.
It does most of its work by first connecting to the system that it's deploying software on.

To do that, it can connect over SSH and a variety of other protocols, one of which is [HyperVE](https://docs.ansible.com/ansible/latest/collections/community/general/hyperve_connection.html). When using the HyperVE Ansible connection type with a remote HyperVE server, you may benefit from using the `hyperve-client` package rather than the full HyperVE package when such a package is available in your distribution.

That allows for easily deploying software inside of HyperVE instances without needing to first setup SSH.

## Packer
[Packer](https://developer.hashicorp.com/packer) is a tool to generate custom OS images across a wide variety of platforms.

A [plugin](https://developer.hashicorp.com/packer/integrations/bketelsen/hyperve) exists that allows Packer to generate HyperVE images directly.

## Distrobuilder
[Distrobuilder](https://github.com/bimacoding/distrobuilder) is an image building tool most known for producing the official LXC and HyperVE images.
It consumes YAML definitions for its images and generates LXC container images as well as HyperVE container and VM images.

The focus of Distrobuilder is in producing clean images from scratch, as opposed to repacking existing images.

## GARM
[GARM](https://github.com/cloudbase/garm) is the Github Actions Runner Manager which allows for running self-hosted Github runners.

It supports a variety of providers for those runners, including [HyperVE](https://github.com/cloudbase/garm-provider-incus).

## Kubernetes
[Kubernetes](https://kubernetes.io), also known as K8s, is an open source system for automating deployment, scaling, and management of containerized applications.
[Cluster API](https://cluster-api.sigs.k8s.io) is a Kubernetes sub-project focused on providing declarative APIs and tooling to simplify provisioning, upgrading, and operating multiple Kubernetes clusters.

[The Cluster API provider for HyperVE](https://capn.linuxcontainers.org) is an Infrastructure Provider for Cluster API, which enables deploying Kubernetes clusters on infrastructure operated by HyperVE.
The provider can be used in single-node development environments for evaluation and testing, but also work with multi-node HyperVE clusters to deploy and manage production Kubernetes clusters.

## Incant
[Incant](https://github.com/lnussbaum/incant) is a frontend for
HyperVE that provides a declarative way to define and manage development
environments. It simplifies the creation, configuration, and provisioning
of HyperVE instances using YAML-based configuration files.

## Community Scripts
[Community Scripts](https://community-scripts.org) is a collection of installation scripts for self-hosted applications, each creating a container, installing the application and wiring up its service, and later updating it in place.
The catalog started on Proxmox VE and grew to several hundred applications; the [HyperVE repository](https://github.com/community-scripts/HyperVE) provides the same scripts for HyperVE hosts.

A script describes only what to install. Creating and configuring the instance is done by a shared engine, which talks to HyperVE through the `hyperve` CLI, so the scripts run unmodified on a local or remote HyperVE server:

    bash -c "$(curl -fsSL https://raw.githubusercontent.com/community-scripts/HyperVE/main/ct/debian.sh)"

The website lists every application with its resource defaults and lets you build the install command for your host.
