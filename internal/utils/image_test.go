/*
Copyright 2026.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

package utils

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
)

const (
	testPluginImage = "quay.io/cephcsi/cephcsi:v3.18.2"
	testVariant     = "rocky9"
)

func TestImageWithVariant(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name        string
		image       string
		variant     string
		want        string
		expectError bool
	}{
		{
			name:    "empty variant keeps the image unchanged",
			image:   testPluginImage,
			variant: "",
			want:    testPluginImage,
		},
		{
			name:    "appends the variant to the tag",
			image:   testPluginImage,
			variant: testVariant,
			want:    "quay.io/cephcsi/cephcsi:v3.18.2-rocky9",
		},
		{
			name:    "handles a registry with a port",
			image:   "registry.example.com:5000/cephcsi/cephcsi:v3.18.2",
			variant: testVariant,
			want:    "registry.example.com:5000/cephcsi/cephcsi:v3.18.2-rocky9",
		},
		{
			name:    "allows a resulting tag of exactly 128 characters",
			image:   "quay.io/cephcsi/cephcsi:" + strings.Repeat("a", maxImageTagLength-len(testVariant)-1),
			variant: testVariant,
			want:    "quay.io/cephcsi/cephcsi:" + strings.Repeat("a", maxImageTagLength-len(testVariant)-1) + "-" + testVariant,
		},
		{
			name:        "rejects a resulting tag longer than 128 characters",
			image:       "quay.io/cephcsi/cephcsi:" + strings.Repeat("a", maxImageTagLength-len(testVariant)),
			variant:     testVariant,
			expectError: true,
		},
		{
			name:        "rejects a digest reference",
			image:       "quay.io/cephcsi/cephcsi@sha256:c5081aaac2cc50043b9e45f126aa310e41402aee0284d588234df2074c6b25b0",
			variant:     testVariant,
			expectError: true,
		},
		{
			name:        "rejects an untagged image",
			image:       "quay.io/cephcsi/cephcsi",
			variant:     testVariant,
			expectError: true,
		},
		{
			name:        "rejects an image with only a registry port",
			image:       "registry.example.com:5000/cephcsi",
			variant:     testVariant,
			expectError: true,
		},
		{
			name:        "rejects an empty image",
			image:       "",
			variant:     testVariant,
			expectError: true,
		},
		{
			name:        "rejects an invalid variant",
			image:       testPluginImage,
			variant:     "rocky9/latest",
			expectError: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			got, err := ImageWithVariant(tt.image, tt.variant)
			if tt.expectError {
				assert.Error(t, err)

				return
			}
			assert.NoError(t, err)
			assert.Equal(t, tt.want, got)
		})
	}
}
