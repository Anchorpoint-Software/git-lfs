package commands

import (
	"bytes"
	"testing"
	"time"

	"github.com/git-lfs/git-lfs/v3/lfs"
	"github.com/stretchr/testify/assert"
)

func TestFetchReporterLimitsProgressPerObject(t *testing.T) {
	out := &bytes.Buffer{}
	now := time.Unix(0, 0)
	r := newFetchReporter(out)
	r.now = func() time.Time { return now }
	r.startBatch([]*lfs.WrappedPointer{
		{Pointer: lfs.NewPointer("a", 100, nil)},
		{Pointer: lfs.NewPointer("b", 200, nil)},
	})

	r.progress("a", 10)
	r.progress("b", 20)
	now = now.Add(199 * time.Millisecond)
	r.progress("a", 30)
	now = now.Add(time.Millisecond)
	r.progress("a", 40)

	assert.Equal(t, `{"event":"progress","oid":"a","done":10,"size":100}
{"event":"progress","oid":"b","done":20,"size":200}
{"event":"progress","oid":"a","done":40,"size":100}
`, out.String())
}
