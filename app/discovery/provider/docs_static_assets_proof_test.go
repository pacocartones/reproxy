package provider

import (
	"os"
	"regexp"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/umputun/reproxy/app/discovery"
)

// throw-away proof: the static provider example of the README "Assets Server" section
// must give an assets (MTStatic) rule serving /web from /var/www.
func TestDocsStaticAssetsExample(t *testing.T) {
	data, err := os.ReadFile("../../../README.md")
	require.NoError(t, err)

	var line string
	for l := range strings.SplitSeq(string(data), "\n") {
		if strings.HasPrefix(l, "1. static provider") {
			line = l
			break
		}
	}
	require.NotEmpty(t, line, "static provider item not found in README")
	t.Logf("README: %s", line)

	m := regexp.MustCompile("For example `([^`]+)`").FindStringSubmatch(line)
	require.Len(t, m, 2, "example rule not found")
	rule := m[1]
	t.Logf("documented rule: %q", rule)

	s := Static{Rules: []string{rule}}
	res, err := s.List()
	require.NoError(t, err)
	require.Len(t, res, 1)
	assert.Equal(t, discovery.MTStatic, res[0].MatchType, "documented rule is not an assets rule")
	assert.Equal(t, "/web", res[0].SrcMatch.String(), "web root")
	assert.Equal(t, "/var/www", res[0].Dst, "assets location")
}
