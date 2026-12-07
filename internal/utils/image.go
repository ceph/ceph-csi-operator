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
	"fmt"
	"strings"
)

// maxImageTagLength is the maximum length of a container image tag as defined
// by the OCI image specification.
const maxImageTagLength = 128

// ImageWithVariant appends the variant to the tag of the provided image
// reference. For example, "quay.io/cephcsi/cephcsi:v3.18.2" with the
// "rocky9" variant becomes "quay.io/cephcsi/cephcsi:v3.18.2-rocky9".
//
// An error is returned when the image is untagged or pinned by digest, since
// a variant cannot unambiguously be applied to such references.
func ImageWithVariant(image, variant string) (string, error) {
	if variant == "" {
		return image, nil
	}
	if image == "" {
		return "", fmt.Errorf("cannot apply image variant %q to an empty image reference", variant)
	}
	if strings.ContainsAny(variant, "/:@ ") {
		return "", fmt.Errorf("invalid image variant %q", variant)
	}
	if strings.Contains(image, "@") {
		return "", fmt.Errorf("cannot apply image variant %q to digest reference %q", variant, image)
	}

	// Only a colon after the last path separator denotes a tag; an earlier
	// colon belongs to a registry port (e.g. "registry:5000/cephcsi").
	lastSlash := strings.LastIndex(image, "/")
	lastColon := strings.LastIndex(image, ":")
	if lastColon <= lastSlash {
		return "", fmt.Errorf("cannot apply image variant %q to untagged image %q", variant, image)
	}

	tag := image[lastColon+1:]
	if len(tag)+len(variant)+1 > maxImageTagLength {
		return "", fmt.Errorf(
			"cannot apply image variant %q: resulting tag would exceed %d characters",
			variant,
			maxImageTagLength,
		)
	}

	return image + "-" + variant, nil
}
