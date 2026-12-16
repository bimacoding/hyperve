//go:build linux

package main

import (
	"fmt"
	"os"
	"os/exec"

	"github.com/spf13/cobra"

	"github.com/bimacoding/hyperve/v7/cmd/hyperve/color"
	"github.com/bimacoding/hyperve/v7/internal/i18n"
	cli "github.com/bimacoding/hyperve/v7/shared/cmd"
	"github.com/bimacoding/hyperve/v7/shared/util"
)

type cmdAdminCluster struct {
	global *cmdGlobal
}

func (c *cmdAdminCluster) command() *cobra.Command {
	cmd := &cobra.Command{}
	cmd.Use = cli.U("cluster")
	cmd.Short = i18n.G("Low-level cluster administration commands")
	cmd.Long = cli.FormatSection(color.DescriptionPrefix, i18n.G(
		`Low level administration tools for inspecting and recovering clusters.`,
	))

	cmd.Run = c.run
	return cmd
}

func (c *cmdAdminCluster) run(_ *cobra.Command, args []string) {
	env := getEnviron()
	path, _ := exec.LookPath("hyperved")
	if path == "" {
		if util.PathExists("/usr/libexec/hyperve/hyperved") {
			path = "/usr/libexec/hyperve/hyperved"
		} else if util.PathExists("/usr/lib/hyperve/hyperved") {
			path = "/usr/lib/hyperve/hyperved"
		} else if util.PathExists("/opt/hyperve/bin/hyperved") {
			path = "/opt/hyperve/bin/hyperved"
			env = append(env, "LD_LIBRARY_PATH=/opt/hyperve/lib/")
		}
	}

	if path == "" {
		fmt.Println(i18n.G(`The "cluster" subcommand requires access to internal server data.
To do so, it's actually part of the "hyperved" binary rather than "hyperve".

You can invoke it through "hyperved cluster".`))
		os.Exit(1) // nolint:revive
	}

	_ = doExec(path, append([]string{"hyperved", "admin", "cluster"}, args...), env)
}
