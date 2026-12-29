package lfsapi

import (
	"context"
	"net/http"
	"net/url"
	"strings"

	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/git-lfs/git-lfs/v3/tr"
)

// maxAuthRefusals is the number of times a server may answer 401 to one
// request, its repeats, redirects and authentication stages included. Without a
// limit, some requests are repeated forever.
const maxAuthRefusals = 5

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

type authRefusalsKey struct{}

// authRefusals returns the number of times a request was answered with 401,
// which the request keeps in its context for as long as it is sent again.
func authRefusals(req *http.Request) *int {
	if count, ok := req.Context().Value(authRefusalsKey{}).(*int); ok {
		return count
	}

	count := new(int)
	*req = *req.WithContext(context.WithValue(req.Context(), authRefusalsKey{}, count))
	return count
}

func countRefusal(req *http.Request, res *http.Response) {
	if res != nil && res.StatusCode == http.StatusUnauthorized {
		*authRefusals(req)++
	}
}

// limitAuth returns the error of a request, or the one which ends its repeats if
// the server has refused it for the last time.
func limitAuth(req *http.Request, res *http.Response, err error) error {
	if errors.IsAuthError(err) && *authRefusals(req) >= maxAuthRefusals {
		return newTooManyAuthAttemptsError(res, req, err)
	}
	return err
}
