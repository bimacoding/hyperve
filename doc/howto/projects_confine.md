(projects-confine)=
# How to confine projects to specific users

You can use projects to confine the activities of different users or clients.
See {ref}`projects-confined` for more information.

How to confine a project to a specific user depends on the authentication method you choose.

## Confine projects to specific TLS clients

You can confine access to specific projects by restricting the TLS client certificate that is used to connect to the HyperVE server.
See {ref}`authentication-tls-certs` for detailed information.

To confine the access from the time the client certificate is added, you must either use token authentication or add the client certificate to the server directly.

Use the following command to add a restricted client certificate:

````{tabs}

```{group-tab} Token authentication

    hyperve config trust add --projects <project_name> --restricted

```

```{group-tab} Add client certificate

    hyperve config trust add-certificate <certificate_file> --projects <project_name> --restricted
```

````

The client can then add the server as a remote in the usual way ([`hyperve remote add <server_name> <token>`](hyperve_remote_add.md) or [`hyperve remote add <server_name> <server_address>`](hyperve_remote_add.md)) and can only access the project or projects that have been specified.

To confine access for an existing certificate, use the following command:

    hyperve config trust edit <fingerprint>

Make sure that `restricted` is set to `true` and specify the projects that the certificate should give access to under `projects`.

```{note}
You can specify the `--project` flag when adding a remote.
This configuration preselects the specified project.
However, it does not confine the client to this project.
```

## Confine projects to specific HyperVE users

HyperVE can be configured to dynamically create projects for all users in a specific user group.
This is usually achieved by having some users be a member of the `hyperve` group but not the `hyperve-admin` group.

Make sure that all user accounts that you want to be able to use HyperVE are a member of this group.

Once a member of the group issues an HyperVE command, HyperVE creates a confined project for this user and switches to this project.
If HyperVE has not been {ref}`initialized <initialize>` at this point, it is automatically initialized (with the default settings).

If you want to customize the project settings, for example, to impose limits or restrictions, you can do so after the project has been created.
To modify the project configuration, you must have full access to HyperVE, which means you must be part of the `hyperve-admin` group and not only the group that you configured as the HyperVE user group.
