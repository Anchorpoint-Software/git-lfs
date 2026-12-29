package lfsapi

import (
	"context"
	"net/http"

	"github.com/git-lfs/git-lfs/v3/errors"
)

// maxRefusedCredentials is the number of credentials a server may refuse for
// one request. Without a limit, a credential helper which always has an answer
// makes a request repeat forever.
const maxRefusedCredentials = 3

type tooManyAuthAttemptsError struct{}

func (tooManyAuthAttemptsError) Error() string { return "too many authentication attempts" }

func (tooManyAuthAttemptsError) HTTPStatus() int { return http.StatusUnauthorized }

// IsTooManyAuthAttempts reports whether authentication was given up for a
// request, so that sending it again is pointless.
func IsTooManyAuthAttempts(err error) bool {
	_, ok := errors.Cause(err).(tooManyAuthAttemptsError)
	return ok
}

type refusalsKey struct{}

// refusals returns the counter of refused credentials of a request, which the
// request keeps in its context for as long as it is sent again.
func refusals(req *http.Request) *int {
	if count, ok := req.Context().Value(refusalsKey{}).(*int); ok {
		return count
	}

	count := new(int)
	*req = *req.WithContext(context.WithValue(req.Context(), refusalsKey{}, count))
	return count
}
