package lfsapi

import (
	"context"
	"net/http"
	"net/url"
	"strings"

	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/git-lfs/git-lfs/v3/tr"
)

// maxRefusedCredentials is the number of credentials a server may refuse for
// one request. Without a limit, a credential helper which always has an answer
// makes a request repeat forever.
const maxRefusedCredentials = 3

// maxAuthStages is the number of answers a multistage authentication may need
// for one request before its credentials count as refused.
const maxAuthStages = 10

type tooManyAuthAttemptsError struct {
	url     string
	message string
}

// newTooManyAuthAttemptsError names the address which answered and what it said
// last, without the parts of the address which can hold secrets.
func newTooManyAuthAttemptsError(res *http.Response, req *http.Request, last error) error {
	target := req.URL
	if res != nil && res.Request != nil {
		target = res.Request.URL
	}

	shown := (&url.URL{Scheme: target.Scheme, Host: target.Host, Path: target.Path}).String()
	// The message for an answer without one of its own repeats the address.
	message := strings.ReplaceAll(last.Error(), target.String(), shown)

	return tooManyAuthAttemptsError{url: shown, message: message}
}

func (e tooManyAuthAttemptsError) Error() string {
	return tr.Tr.Get("too many authentication attempts for %s: %s", e.url, e.message)
}

func (tooManyAuthAttemptsError) HTTPStatus() int { return http.StatusUnauthorized }

// IsTooManyAuthAttempts reports whether authentication was given up for a
// request, so that sending it again is pointless.
func IsTooManyAuthAttempts(err error) bool {
	_, ok := errors.Cause(err).(tooManyAuthAttemptsError)
	return ok
}

// authState is what a request has been through while authenticating.
type authState struct {
	refused int
	stages  int
}

type authStateKey struct{}

// authStateOf returns the state of a request, which the request keeps in its
// context for as long as it is sent again, redirects included.
func authStateOf(req *http.Request) *authState {
	if state, ok := req.Context().Value(authStateKey{}).(*authState); ok {
		return state
	}

	state := &authState{}
	*req = *req.WithContext(context.WithValue(req.Context(), authStateKey{}, state))
	return state
}
