package errors_test

import (
	"net/http"
	"testing"

	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/stretchr/testify/assert"
)

type statusError struct{ status int }

func (e statusError) Error() string   { return "status" }
func (e statusError) HTTPStatus() int { return e.status }

type responseError struct{ res *http.Response }

func (e responseError) Error() string                { return "response" }
func (e responseError) HTTPResponse() *http.Response { return e.res }

func TestHTTPStatus(t *testing.T) {
	assert.Equal(t, 0, errors.HTTPStatus(nil))
	assert.Equal(t, 0, errors.HTTPStatus(errors.New("plain")))
	assert.Equal(t, 404, errors.HTTPStatus(statusError{404}))
	assert.Equal(t, 404, errors.HTTPStatus(errors.Wrap(statusError{404}, "wrapped")))
	assert.Equal(t, 401, errors.HTTPStatus(errors.NewAuthError(statusError{401})))
	assert.Equal(t, 500, errors.HTTPStatus(errors.NewRetriableError(responseError{&http.Response{StatusCode: 500}})))
	assert.Equal(t, 0, errors.HTTPStatus(responseError{}))
}
