package tq

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/git-lfs/git-lfs/v3/fs"
	"github.com/git-lfs/git-lfs/v3/lfsapi"
	"github.com/git-lfs/git-lfs/v3/lfshttp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

var testOid = strings.Repeat("a", 64)

type environment map[string]string

func (e environment) Get(key string) (string, bool) {
	value, ok := e[key]
	return value, ok
}

// downloadOne downloads one object from a server whose batch answer holds the
// objects returned by answer, and returns the finished queue, the errors given
// for objects and how often the download link was requested.
func downloadOne(t *testing.T, answer func(srvURL string) []map[string]any) (*TransferQueue, map[string]error, int) {
	var requests int32
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/objects/batch") {
			w.Header().Set("Content-Type", "application/vnd.git-lfs+json")
			json.NewEncoder(w).Encode(map[string]any{"transfer": "basic", "objects": answer(srv.URL)})
			return
		}

		if atomic.AddInt32(&requests, 1) > 50 {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		w.Header().Set("Lfs-Authenticate", "Basic")
		w.WriteHeader(http.StatusUnauthorized)
	}))
	t.Cleanup(srv.Close)

	c, err := lfsapi.NewClient(lfshttp.NewContext(nil, nil, map[string]string{
		"lfs.url":                 srv.URL + "/api",
		"lfs.transfer.maxretries": "1",
	}))
	require.Nil(t, err)

	dir := t.TempDir()
	manifest := NewManifest(fs.New(environment{}, dir, dir, dir, 0755), c, "download", "origin")

	objectErrors := make(map[string]error)
	q := NewTransferQueue(Download, manifest, "origin", OnObjectError(func(oid string, err error) {
		objectErrors[oid] = err
	}))

	done := make(chan struct{})
	go func() {
		q.Add("a.dat", t.TempDir()+"/a.dat", testOid, 3, false, nil)
		q.Wait()
		close(done)
	}()

	select {
	case <-done:
	case <-time.After(30 * time.Second):
		t.Fatal("the queue did not finish")
	}

	return q, objectErrors, int(atomic.LoadInt32(&requests))
}

func link(authenticated bool, query string) func(string) []map[string]any {
	return func(srvURL string) []map[string]any {
		return []map[string]any{{
			"oid":           testOid,
			"size":          3,
			"authenticated": authenticated,
			"actions": map[string]any{
				"download": map[string]any{"href": srvURL + "/storage/" + testOid + query},
			},
		}}
	}
}

func TestDownloadLinkRefusingATokenIsGivenUp(t *testing.T) {
	_, objectErrors, requests := downloadOne(t, link(false, "?token=abc"))

	require.NotNil(t, objectErrors[testOid])
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(objectErrors[testOid]))
	assert.Equal(t, 5, requests)
}

func TestAuthenticatedDownloadLinkRefusingIsGivenUp(t *testing.T) {
	_, objectErrors, requests := downloadOne(t, link(true, ""))

	require.NotNil(t, objectErrors[testOid])
	assert.Equal(t, http.StatusUnauthorized, errors.HTTPStatus(objectErrors[testOid]))
	assert.Equal(t, 5, requests)
}

func TestObjectErrorOfARequestedObject(t *testing.T) {
	q, objectErrors, _ := downloadOne(t, func(string) []map[string]any {
		return []map[string]any{{
			"oid": testOid, "size": 3,
			"error": map[string]any{"code": 410, "message": "removed"},
		}}
	})

	require.NotNil(t, objectErrors[testOid])
	assert.Equal(t, 410, errors.HTTPStatus(objectErrors[testOid]))
	assert.Empty(t, q.GeneralErrors())
}

func TestObjectErrorWithoutObjectIsGeneral(t *testing.T) {
	q, objectErrors, _ := downloadOne(t, func(string) []map[string]any {
		return []map[string]any{{
			"error": map[string]any{"code": 507, "message": "no space"},
		}}
	})

	assert.Empty(t, objectErrors)
	require.Len(t, q.GeneralErrors(), 1)
	assert.Equal(t, 507, errors.HTTPStatus(q.GeneralErrors()[0]))
	assert.Contains(t, q.GeneralErrors()[0].Error(), "no space")
}
