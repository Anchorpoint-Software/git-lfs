package commands

import (
	"encoding/json"
	"io"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/git-lfs/git-lfs/v3/errors"
	"github.com/git-lfs/git-lfs/v3/lfs"
	"github.com/git-lfs/git-lfs/v3/tq"
	"github.com/git-lfs/git-lfs/v3/tr"
)

// fetchProgressInterval limits the progress events of one object to five a
// second.
const fetchProgressInterval = 200 * time.Millisecond

type fetchProgressEvent struct {
	Event string `json:"event"`
	Oid   string `json:"oid"`
	Done  int64  `json:"done"`
	Size  int64  `json:"size"`
}

type fetchDoneEvent struct {
	Event string `json:"event"`
	Oid   string `json:"oid"`
}

type fetchFailedEvent struct {
	Event   string `json:"event"`
	Oid     string `json:"oid"`
	Message string `json:"message"`
	Status  int    `json:"status,omitempty"`
}

type fetchBatchEvent struct {
	Event  string `json:"event"`
	Failed int    `json:"failed"`
}

// fetchReporter writes the events of `fetch --report`, one JSON object per
// line. Each line is a single unbuffered write, so a reader sees it at once.
type fetchReporter struct {
	mu   sync.Mutex
	out  io.Writer
	now  func() time.Time
	size map[string]int64
	last map[string]time.Time
}

func newFetchReporter(out io.Writer) *fetchReporter {
	return &fetchReporter{out: out, now: time.Now}
}

// startBatch forgets everything about the previous batch.
func (r *fetchReporter) startBatch(pointers []*lfs.WrappedPointer) {
	r.mu.Lock()
	defer r.mu.Unlock()

	r.size = make(map[string]int64, len(pointers))
	r.last = make(map[string]time.Time)
	for _, p := range pointers {
		r.size[p.Oid] = p.Size
	}
}

// progress is called by the transfer workers, concurrently.
func (r *fetchReporter) progress(oid string, read int64) {
	r.mu.Lock()
	defer r.mu.Unlock()

	now := r.now()
	if last, ok := r.last[oid]; ok && now.Sub(last) < fetchProgressInterval {
		return
	}
	r.last[oid] = now
	r.write(fetchProgressEvent{"progress", oid, read, r.size[oid]})
}

func (r *fetchReporter) done(oid string) {
	r.mu.Lock()
	defer r.mu.Unlock()

	r.write(fetchDoneEvent{"done", oid})
}

func (r *fetchReporter) failed(oid, message string, status int) {
	r.mu.Lock()
	defer r.mu.Unlock()

	r.write(fetchFailedEvent{"failed", oid, message, status})
}

func (r *fetchReporter) batch(failed int) {
	r.mu.Lock()
	defer r.mu.Unlock()

	r.write(fetchBatchEvent{"batch", failed})
}

func (r *fetchReporter) write(event interface{}) {
	line, err := json.Marshal(event)
	if err != nil {
		ExitWithError(err)
	}
	if _, err := r.out.Write(append(line, '\n')); err != nil {
		ExitWithError(err)
	}
}

// maxGeneralMessage bounds the message of an object without an error of its
// own, which is repeated for every such object.
const maxGeneralMessage = 2048

// fetchErrors collects the errors of the objects of one batch.
type fetchErrors struct {
	mu     sync.Mutex
	byOid  map[string][]string
	status map[string]int
}

func newFetchErrors() *fetchErrors {
	return &fetchErrors{byOid: make(map[string][]string), status: make(map[string]int)}
}

func (e *fetchErrors) add(oid string, err error) {
	e.mu.Lock()
	defer e.mu.Unlock()

	if message := err.Error(); !slices.Contains(e.byOid[oid], message) {
		e.byOid[oid] = append(e.byOid[oid], message)
	}
	e.status[oid] = errors.HTTPStatus(err)
}

// reason returns why the object failed, from its own errors or else from the
// general ones of the batch, and the HTTP status if one is known.
func (e *fetchErrors) reason(oid string, general []error) (string, int) {
	e.mu.Lock()
	defer e.mu.Unlock()

	if own := e.byOid[oid]; len(own) > 0 {
		return strings.Join(own, "\n"), e.status[oid]
	}

	var messages []string
	status := 0
	for _, err := range general {
		if status == 0 {
			status = errors.HTTPStatus(err)
		}
		if message := err.Error(); !slices.Contains(messages, message) {
			messages = append(messages, message)
		}
	}
	joined := strings.Join(messages, "\n")
	if joined == "" {
		return tr.Tr.Get("Object was not downloaded"), status
	}
	if len(joined) > maxGeneralMessage {
		joined = strings.ToValidUTF8(joined[:maxGeneralMessage], "")
	}
	return joined, status
}

// fetchReported downloads one batch and reports exactly one "done" or "failed"
// event for each of the given pointers, followed by one "batch" event.
func fetchReported(allPointers []*lfs.WrappedPointer, r *fetchReporter) {
	r.startBatch(allPointers)

	// Errors are collected for the panic log, which this process writes long
	// before it ends.
	defer ErrorBuffer.Reset()

	missing, meter, logger := pointersToFetch(allPointers, nil, os.Stderr)
	defer logger.Close()
	defer meter.Finish()

	queued := make(map[*lfs.WrappedPointer]bool, len(missing))
	waiting := make(map[string]int, len(missing))
	for _, p := range missing {
		queued[p] = true
		waiting[p.Oid]++
	}
	for _, p := range allPointers {
		if !queued[p] {
			r.done(p.Oid)
		}
	}

	// Even an empty queue connects to a pure SSH remote when it finishes.
	if len(missing) == 0 {
		r.batch(0)
		return
	}

	errs := newFetchErrors()
	q := newDownloadQueue(
		getTransferManifestOperationRemote("download", cfg.Remote()),
		cfg.Remote(), tq.WithProgress(meter), tq.OnObjectError(errs.add),
	)
	meter.OnFileBytes = r.progress

	var wg sync.WaitGroup
	transfers := q.Watch()
	wg.Add(1)
	go func() {
		defer wg.Done()
		for t := range transfers {
			if waiting[t.Oid] == 0 {
				continue
			}
			// A transfer also succeeds if its file could not be put in
			// place while another one of that name exists.
			if objectInStore(t.Oid, t.Size) {
				waiting[t.Oid]--
				r.done(t.Oid)
			} else {
				errs.add(t.Oid, errors.New(tr.Tr.Get("[%v] Object in the local store is incomplete", t.Oid)))
			}
		}
	}()

	for _, p := range missing {
		// The queue knows each transfer by name only when it reports the
		// bytes read, so the object ID is used as the name.
		_, path, oid, size, isMissing, err := downloadTransfer(p)
		q.Add(oid, path, oid, size, isMissing, err)
	}
	q.Wait()
	wg.Wait()

	for _, err := range q.Errors() {
		FullError(err)
	}

	failed := 0
	for _, p := range missing {
		if waiting[p.Oid] == 0 {
			continue
		}
		waiting[p.Oid]--
		if objectInStore(p.Oid, p.Size) {
			r.done(p.Oid)
		} else {
			message, status := errs.reason(p.Oid, q.GeneralErrors())
			r.failed(p.Oid, message, status)
			failed++
		}
	}
	r.batch(failed)
}
