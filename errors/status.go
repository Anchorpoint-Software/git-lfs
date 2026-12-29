package errors

import "net/http"

// HTTPStatus returns the HTTP status code behind an error, or 0 if none is
// known, as for network errors.
func HTTPStatus(err error) int {
	switch cause := Cause(err).(type) {
	case interface{ HTTPStatus() int }:
		return cause.HTTPStatus()
	case interface{ HTTPResponse() *http.Response }:
		if res := cause.HTTPResponse(); res != nil {
			return res.StatusCode
		}
	}
	return 0
}
