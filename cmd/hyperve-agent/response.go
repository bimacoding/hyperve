package main

import (
	"net/http"

	"github.com/bimacoding/hyperve/v7/shared/api"
)

type devHyperVEResponse struct {
	content any
	code    int
	ctype   string
}

func errorResponse(code int, msg string) *devHyperVEResponse {
	return &devHyperVEResponse{msg, code, "raw"}
}

func okResponse(ct any, ctype string) *devHyperVEResponse {
	return &devHyperVEResponse{ct, http.StatusOK, ctype}
}

func smartResponse(err error) *devHyperVEResponse {
	if err == nil {
		return okResponse(nil, "")
	}

	statusCode, found := api.StatusErrorMatch(err)
	if found {
		return errorResponse(statusCode, err.Error())
	}

	return errorResponse(http.StatusInternalServerError, err.Error())
}
