//go:build !linux

package main

import (
	"github.com/spf13/cobra"

	"github.com/bimacoding/hyperve/v7/cmd/hyperve/color"
	"github.com/bimacoding/hyperve/v7/internal/i18n"
	cli "github.com/bimacoding/hyperve/v7/shared/cmd"
)

type cmdAdmin struct {
	global *cmdGlobal
}

func (c *cmdAdmin) command() *cobra.Command {
	cmd := &cobra.Command{}
	cmd.Use = cli.U("admin")
	cmd.Short = i18n.G("Manage hyperve daemon")
	cmd.Long = cli.FormatSection(color.DescriptionPrefix, i18n.G(
		`Manage hyperve daemon`,
	))

	// os
	adminOSCmd := cmdAdminOS{global: c.global}
	cmd.AddCommand(adminOSCmd.command())

	// recover sub-command
	adminRecoverCmd := cmdAdminRecover{global: c.global}
	cmd.AddCommand(adminRecoverCmd.command())

	// sql sub-command
	sqlCmd := cmdAdminSQL{global: c.global}
	cmd.AddCommand(sqlCmd.command())

	// update-certificate sub-command
	updateCertCmd := cmdAdminUpdateCertificate{global: c.global}
	cmd.AddCommand(updateCertCmd.command())

	return cmd
}
