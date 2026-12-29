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

func assertGivenUp(t *testing.T, err error) {
	require.NotNil(t, err)
	assert.True(t, IsTooManyAuthAttempts(err))
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(err))
}

func TestDoWithAuthGivesUpAfterRefusedCredentials(t *testing.T) {
	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo?secret=1", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	assertGivenUp(t, err)
	assert.Contains(t, err.Error(), "/repo/lfs/foo: ")
	assert.NotContains(t, err.Error(), "secret")
	assert.Equal(t, 4, helper.rejected)
	assert.Equal(t, maxAuthRefusals, called)
}

func TestDoWithAuthGivesUpOnTokenLinks(t *testing.T) {
	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo?token=abc", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	assertGivenUp(t, err)
	assert.Equal(t, 0, helper.rejected)
	assert.Equal(t, maxAuthRefusals, called)
}

// redirected answers like a host which wants credentials and then redirects to
// another one, which refuses the given number of sets of credentials.
func redirected(t *testing.T, refusals int32) (error, int) {
	var seen, answers int32
	other := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if len(req.Header.Get("Authorization")) == 0 || atomic.AddInt32(&seen, 1) <= refusals {
			atomic.AddInt32(&answers, 1)
			refuse(w)
		}
	}))
	t.Cleanup(other.Close)

	helper := &countingCredentialHelper{mockCredentialHelper: newMockCredentialHelper()}
	_, err, _ := authAttempt(t, helper, "/repo/lfs/foo", func(_ string, w http.ResponseWriter, req *http.Request) {
		if len(req.Header.Get("Authorization")) == 0 {
			atomic.AddInt32(&answers, 1)
			refuse(w)
			return
		}
		w.Header().Set("Location", other.URL+"/elsewhere")
		w.WriteHeader(http.StatusTemporaryRedirect)
	})

	return err, int(atomic.LoadInt32(&answers))
}

func TestDoWithAuthSignsInBehindARedirect(t *testing.T) {
	err, _ := redirected(t, 1)
	assert.Nil(t, err)
}

func TestDoWithAuthCountsRefusalsAcrossRedirects(t *testing.T) {
	err, answers := redirected(t, 100)
	assertGivenUp(t, err)
	assert.Equal(t, maxAuthRefusals, answers)
}

func TestDoWithAuthGivesUpOnEndlessMultistage(t *testing.T) {
	helper := &countingCredentialHelper{
		mockCredentialHelper: newMockCredentialHelper(),
		extra:                creds.Creds{"continue": []string{"1"}},
	}
	_, err, called := authAttempt(t, helper, "/repo/lfs/foo", func(_ string, w http.ResponseWriter, _ *http.Request) {
		refuse(w)
	})

	assertGivenUp(t, err)
	assert.Equal(t, maxAuthRefusals, called)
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
