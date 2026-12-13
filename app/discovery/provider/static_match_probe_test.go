package provider

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/umputun/reproxy/app/discovery"
)

// probe for docs/backlog/static-wildcard-anchored-source-never-matches.md
func TestStatic_MatchAnchoredWildcardSource(t *testing.T) {
	for _, rule := range []string{
		"*,^/(.*),http://127.0.0.1:19001/$1",
		"*,/(.*),http://127.0.0.1:19001/$1",
	} {
		t.Run(rule, func(t *testing.T) {
			svc := discovery.NewService([]discovery.Provider{&Static{Rules: []string{rule}}}, 10*time.Millisecond)
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			go func() { _ = svc.Run(ctx) }()
			require.Eventually(t, func() bool { return len(svc.Mappers()) > 0 }, time.Second, 10*time.Millisecond)
			t.Logf("mappers: %+v", svc.Mappers())
			for _, host := range []string{"localhost", "example.com", ""} {
				res := svc.Match(host, "/x")
				require.Len(t, res.Routes, 1, "host %q", host)
				assert.Equal(t, discovery.MTProxy, res.MatchType)
				assert.Equal(t, "http://127.0.0.1:19001/x", res.Routes[0].Destination, "host %q", host)
			}
		})
	}
}
