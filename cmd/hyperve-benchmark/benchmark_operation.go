package main

import (
	hyperve "github.com/bimacoding/hyperve/v7/client"
	"github.com/bimacoding/hyperve/v7/shared/api"
)

func createContainer(c hyperve.InstanceServer, fingerprint string, name string, privileged bool) error {
	config := map[string]string{}
	if privileged {
		config["security.privileged"] = "true"
	}

	config[userConfigKey] = "true"

	req := api.InstancesPost{
		Name: name,
		Source: api.InstanceSource{
			Type:        "image",
			Fingerprint: fingerprint,
		},
	}

	req.Config = config

	op, err := c.CreateInstance(req)
	if err != nil {
		return err
	}

	return op.Wait()
}

func startContainer(c hyperve.InstanceServer, name string) error {
	op, err := c.UpdateInstanceState(
		name, api.InstanceStatePut{Action: "start", Timeout: -1}, "",
	)
	if err != nil {
		return err
	}

	return op.Wait()
}

func stopContainer(c hyperve.InstanceServer, name string) error {
	op, err := c.UpdateInstanceState(
		name, api.InstanceStatePut{Action: "stop", Timeout: -1, Force: true}, "",
	)
	if err != nil {
		return err
	}

	return op.Wait()
}

func freezeContainer(c hyperve.InstanceServer, name string) error {
	op, err := c.UpdateInstanceState(
		name, api.InstanceStatePut{Action: "freeze", Timeout: -1}, "",
	)
	if err != nil {
		return err
	}

	return op.Wait()
}

func deleteContainer(c hyperve.InstanceServer, name string) error {
	op, err := c.DeleteInstance(name)
	if err != nil {
		return err
	}

	return op.Wait()
}

func copyImage(c hyperve.InstanceServer, s hyperve.ImageServer, image api.Image) error {
	op, err := c.CopyImage(s, image, nil)
	if err != nil {
		return err
	}

	return op.Wait()
}
