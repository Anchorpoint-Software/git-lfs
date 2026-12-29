package lfsapi

import (
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/git-lfs/git-lfs/v3/creds"
	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/git-lfs/git-lfs/v3/git"
	"github.com/git-lfs/git-lfs/v3/lfshttp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type countingCredentialHelper struct {
	*mockCredentialHelper
	extra    creds.Creds
	rejected int
}

func (h *countingCredentialHelper) Fill(input creds.Creds) (creds.Creds, error) {
	output, err := h.mockCredentialHelper.Fill(input)
	for key, value := range h.extra {
		output[key] = value
	}
	return output, err
}

func (h *countingCredentialHelper) Reject(c creds.Creds) error {
	h.rejected++
	return h.mockCredentialHelper.Reject(c)
}

// authAttempt sends a request to a server which answers with the given handler
// and returns the client's answer and the number of requests it took.
func authAttempt(t *testing.T, helper creds.CredentialHelper, path string, handler func(srvURL string, w http.ResponseWriter, req *http.Request)) (*http.Response, error, int) {
	var called int32
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if atomic.AddInt32(&called, 1) > 50 {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		handler(srv.URL, w, req)
	}))
	t.Cleanup(srv.Close)

	c, err := NewClient(lfshttp.NewContext(git.NewReadOnlyConfig("", ""),
		nil, map[string]string{"lfs.url": srv.URL + "/repo/lfs"}))
	require.Nil(t, err)
	c.Credentials = helper

	req, err := http.NewRequest("GET", srv.URL+path, nil)
	require.Nil(t, err)

	res, err := c.DoWithAuth("", c.Endpoints.AccessFor(srv.URL+"/repo/lfs"), req)
	return res, err, int(atomic.LoadInt32(&called))
}

func refuse(w http.ResponseWriter) {
	w.Header().Set("Lfs-Authenticate", "Basic")
	w.WriteHeader(http.StatusUnauthorized)
}

func TestDoWithAuthGivesUpAfterRefusedCredentials(t *testing.T) {
	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo?secret=1", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	require.NotNil(t, err)
	assert.True(t, IsTooManyAuthAttempts(err))
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(err))
	assert.Contains(t, err.Error(), "/repo/lfs/foo: ")
	assert.NotContains(t, err.Error(), "secret")
	assert.Equal(t, 3, helper.rejected)
	assert.Equal(t, 4, called)
}

func TestDoWithAuthDoesNotRepeatTokenLinks(t *testing.T) {
	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo?token=abc", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	require.NotNil(t, err)
	assert.True(t, errors.IsAuthError(err))
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(err))
	assert.Equal(t, 0, helper.rejected)
	// Once without authentication, once more after learning that the server
	// uses basic authentication.
	assert.Equal(t, 2, called)
}

func TestDoWithAuthCountsARefusalOncePerRedirect(t *testing.T) {
	var other *httptest.Server
	var redirected int32
	other = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		// Refuses the first two sets of credentials.
		if len(req.Header.Get("Authorization")) == 0 || atomic.AddInt32(&redirected, 1) <= 2 {
			refuse(w)
		}
	}))
	defer other.Close()

	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	res, err, _ := authAttempt(t, helper, "/repo/lfs/foo", func(srvURL string, w http.ResponseWriter, req *http.Request) {
		if len(req.Header.Get("Authorization")) == 0 {
			refuse(w)
			return
		}
		w.Header().Set("Location", other.URL+"/elsewhere")
		w.WriteHeader(http.StatusTemporaryRedirect)
	})

	require.Nil(t, err)
	assert.Equal(t, http.StatusOK, res.StatusCode)
	assert.Equal(t, 2, helper.rejected)
}

func TestDoWithAuthGivesUpOnEndlessMultistage(t *testing.T) {
	helper := &countingCredentialHelper{
		mockCredentialHelper: newMockCredentialHelper(),
		extra:                creds.Creds{"continue": []string{"1"}},
	}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	require.NotNil(t, err)
	assert.True(t, IsTooManyAuthAttempts(err))
	assert.Equal(t, 3, helper.rejected)
	assert.Equal(t, 1+maxAuthStages+3, called)
}

type emptyCredentialHelper struct{ *mockCredentialHelper }

func (emptyCredentialHelper) Fill(creds.Creds) (creds.Creds, error) { return nil, nil }

func TestDoWithAuthWithoutCredentialsCountsAsRefused(t *testing.T) {
	helper := emptyCredentialHelper{newMockCredentialHelper()}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	require.NotNil(t, err)
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(err))
	assert.Equal(t, 1, called)
}
