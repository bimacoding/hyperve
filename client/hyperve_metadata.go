package hyperve

import (
	"errors"

	"github.com/bimacoding/hyperve/v7/shared/api"
)

// GetMetadataConfiguration returns a configuration metadata struct.
func (r *ProtocolHyperVE) GetMetadataConfiguration() (*api.MetadataConfiguration, error) {
	metadataConfiguration := api.MetadataConfiguration{}

	if !r.HasExtension("metadata_configuration") {
		return nil, errors.New("The server is missing the required \"metadata_configuration\" API extension")
	}

	_, err := r.queryStruct("GET", "/metadata/configuration", nil, "", &metadataConfiguration)
	if err != nil {
		return nil, err
	}

	return &metadataConfiguration, nil
}
