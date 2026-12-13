package consulcatalog

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// throw-away proof: README "Consul Catalog provider" documents
// "`reproxy.port` - destination port for the discovered service".
func TestDocsConsulPortTag(t *testing.T) {
	clientMock := &ConsulClientMock{GetFunc: func() ([]consulService, error) {
		return []consulService{{
			ServiceID:      "id1",
			ServiceName:    "name1",
			ServiceAddress: "addr1",
			ServicePort:    8080,
			Labels: map[string]string{
				"reproxy.route": "^/api/(.*)",
				"reproxy.port":  "9000",
			},
		}}, nil
	}}

	cc := &ConsulCatalog{client: clientMock}
	res, err := cc.List()
	require.NoError(t, err)
	require.Len(t, res, 1)
	assert.Equal(t, "http://addr1:9000/$1", res[0].Dst, "destination ignores reproxy.port")
	assert.Equal(t, "http://addr1:9000/ping", res[0].PingURL, "ping ignores reproxy.port")
}
