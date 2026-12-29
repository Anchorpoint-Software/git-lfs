package lfsapi

import (
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/git-lfs/git-lfs/v3/creds"
	"github.com/git-lfs/git-lfs/v3/git"
	"github.com/git-lfs/git-lfs/v3/lfshttp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func behaviourClient(t *testing.T, url string, config map[string]string) (*Client, *mockCredentialHelper) {
	env := map[string]string{"lfs.url": url + "/repo/lfs"}
	for key, value := range config {
		env[key] = value
	}
	c, err := NewClient(lfshttp.NewContext(git.NewReadOnlyConfig("", ""), nil, env))
	require.Nil(t, err)
	helper := newMockCredentialHelper()
	c.Credentials = helper
	return c, helper
}

func behaviourRequest(t *testing.T, c *Client, url string) (*http.Response, error) {
	req, err := http.NewRequest("GET", url+"/repo/lfs/foo", nil)
	require.Nil(t, err)
	return c.DoWithAuth("", c.Endpoints.AccessFor(url+"/repo/lfs"), req)
}

// basicHost takes only basic authentication.
func basicHost(t *testing.T) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if _, _, ok := req.BasicAuth(); !ok {
			w.Header().Set("Lfs-Authenticate", "Basic")
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestNegotiateRedirectingToABasicHost(t *testing.T) {
	other := basicHost(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Location", other.URL+"/elsewhere")
		w.WriteHeader(http.StatusTemporaryRedirect)
	}))
	defer srv.Close()

	c, _ := behaviourClient(t, srv.URL, nil)
	c.Endpoints.SetAccess(creds.NewAccess(creds.NegotiateAccess, srv.URL+"/repo/lfs"))

	// The first request learns how to sign in, the second one succeeds.
	_, err := behaviourRequest(t, c, srv.URL)
	require.NotNil(t, err)
	res, err := behaviourRequest(t, c, srv.URL)

	require.Nil(t, err)
	assert.Equal(t, http.StatusOK, res.StatusCode)
}

func TestRequestWithExtraHeaderIsSentOnce(t *testing.T) {
	var called int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		atomic.AddInt32(&called, 1)
		assert.Equal(t, []string{"Bearer abc"}, req.Header["Authorization"])
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer srv.Close()

	c, _ := behaviourClient(t, srv.URL, map[string]string{"http.extraheader": "Authorization: Bearer abc"})
	_, err := behaviourRequest(t, c, srv.URL)

	assert.NotNil(t, err)
	assert.EqualValues(t, 1, atomic.LoadInt32(&called))
}

func TestCredentialsOfTheRedirectingHostAreApproved(t *testing.T) {
	other := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer other.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if _, _, ok := req.BasicAuth(); !ok {
			w.Header().Set("Lfs-Authenticate", "Basic")
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		w.Header().Set("Location", other.URL+"/elsewhere")
		w.WriteHeader(http.StatusTemporaryRedirect)
	}))
	defer srv.Close()

	c, helper := behaviourClient(t, srv.URL, nil)
	_, err := behaviourRequest(t, c, srv.URL)

	require.Nil(t, err)
	assert.True(t, helper.IsApproved(creds.Creds{
		"username": []string{"user"},
		"password": []string{"pass"},
		"protocol": []string{"http"},
		"host":     []string{srv.Listener.Addr().String()},
	}))
}
