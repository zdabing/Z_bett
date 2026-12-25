// SPDX-License-Identifier: GPL-3.0
// Bettbox v1.20.6 (9585099), core/profile/nodes.go.
package bettbox

import (
	"encoding/json"
	"errors"
	"maps"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/dlclark/regexp2"
	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/constant/features"
	yamlv3 "go.yaml.in/yaml/v3"
)

type PatchNode struct {
	Proxy    map[string]any `json:"proxy"`
	Dialer   string         `json:"dialer"`
	Groups   []string       `json:"groups"`
	Beside   string         `json:"beside"`
	Regions  bool           `json:"regions"`
	Landing  bool           `json:"landing"`
	Scripted bool           `json:"scripted"`
}

type ParseNodesResult struct {
	Proxies []map[string]any `json:"proxies"`
	Invalid int              `json:"invalid"`
	Error   string           `json:"error,omitempty"`
	Reason  string           `json:"reason,omitempty"`
	Detail  string           `json:"detail,omitempty"`
}

const (
	regionMarker      = "x-region"
	regionNodesMarker = "x-region-nodes"
	nodeMarker        = "x-node"
)

var nodeProtectedProxyNames = []string{"DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS", "PASS-RULE"}

// ParseNodesFile reads and validates YAML or share-link proxies from disk.
func ParseNodesFile(path string) (ParseNodesResult, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return ParseNodesResult{}, err
	}
	return ParseNodes(string(data)), nil
}

// ParseNodes parses YAML mappings or V2Ray/Clash share links and validates each proxy via adapter.ParseProxy.
func ParseNodes(text string) ParseNodesResult {
	result := ParseNodesResult{}
	proxies, invalid, err := parseNodesInternal(text)
	result.Proxies = proxies
	result.Invalid = invalid
	if err != nil {
		result.Error = err.Error()
		var importErr *importError
		if errors.As(err, &importErr) && importErr.Reason != importReasonInvalid {
			result.Reason = importErr.Reason
			result.Detail = importErr.Detail
		}
	}
	return result
}

func nodeMappings(value any) []map[string]any {
	switch typed := value.(type) {
	case map[string]any:
		if proxies, ok := typed["proxies"]; ok {
			return nodeMappings(proxies)
		}
		if _, ok := typed["type"]; ok {
			return []map[string]any{typed}
		}
	case []any:
		mappings := make([]map[string]any, 0, len(typed))
		for _, item := range typed {
			if mapping, ok := item.(map[string]any); ok {
				mappings = append(mappings, mapping)
			}
		}
		return mappings
	}
	return nil
}

func parseNodesInternal(text string) ([]map[string]any, int, error) {
	text = invisibleChars.Replace(text)
	if strings.TrimSpace(text) == "" {
		return nil, 0, errors.New("empty content")
	}
	mappings, yamlErr := yamlNodeMappings(text)
	skipped := 0
	if len(mappings) == 0 {
		converted, skippedLines, err := convertShareLinks(text)
		if err != nil {
			var importErr *importError
			specific := errors.As(err, &importErr) && importErr.Reason != importReasonInvalid && importErr.Reason != importReasonNoLinks
			if yamlErr != nil && !specific && !strings.Contains(text, "://") {
				return nil, 0, yamlErr
			}
			return nil, 0, err
		}
		mappings = converted
		skipped = skippedLines
	}
	valid := make([]map[string]any, 0, len(mappings))
	var lastErr error
	for _, mapping := range mappings {
		if !ensureNodeName(mapping) {
			lastErr = errors.New("missing name")
			continue
		}
		delete(mapping, "dialer-proxy")
		if err := checkUnsupportedProxy(mapping); err != nil {
			lastErr = moreSpecificImportError(lastErr, err)
			continue
		}
		proxy, err := adapter.ParseProxy(mapping)
		if err != nil {
			lastErr = moreSpecificImportError(lastErr, err)
			continue
		}
		_ = proxy.Close()
		normalized, err := plainYamlValue(mapping)
		if err == nil {
			if normMap, ok := normalized.(map[string]any); ok {
				mapping = normMap
			}
		}
		valid = append(valid, mapping)
	}
	if len(valid) == 0 {
		if lastErr == nil {
			lastErr = errors.New("no proxies found")
		}
		return nil, len(mappings) + skipped, lastErr
	}
	return valid, len(mappings) - len(valid) + skipped, nil
}

func checkUnsupportedProxy(mapping map[string]any) error {
	kind, _ := mapping["type"].(string)
	kind = strings.ToLower(kind)
	network, _ := mapping["network"].(string)
	network = strings.ToLower(network)
	switch kind {
	case "naive":
		if features.NoNaive {
			return &importError{Reason: importReasonUnsupportedTransport, Detail: "naive"}
		}
	case "vmess":
		if network == "xhttp" || network == "quic" {
			return &importError{Reason: importReasonUnsupportedTransport, Detail: "vmess+" + network}
		}
	case "vless":
		switch network {
		case "kcp", "mkcp":
			return &importError{Reason: importReasonUnsupportedTransport, Detail: "vless+kcp"}
		case "quic":
			return &importError{Reason: importReasonUnsupportedTransport, Detail: "vless+quic"}
		}
	case "trojan":
		switch network {
		case "", "tcp", "ws", "grpc":
		default:
			return &importError{Reason: importReasonUnsupportedTransport, Detail: "trojan+" + network}
		}
	case "hysteria2":
		if obfs, _ := mapping["obfs"].(string); obfs != "" {
			switch strings.ToLower(obfs) {
			case "none", "salamander", "gecko":
			default:
				return &importError{Reason: importReasonUnsupportedTransport, Detail: "hysteria2 obfs " + strings.ToLower(obfs)}
			}
		}
	}
	return nil
}

// PatchNodesFile injects library/landing nodes into a rendered YAML config without losing unrelated sections.
func PatchNodesFile(configPath, nodesPath, outPath string) error {
	nodesData, err := os.ReadFile(nodesPath)
	if err != nil {
		return err
	}
	var nodes []PatchNode
	if err := json.Unmarshal(nodesData, &nodes); err != nil {
		return err
	}
	cfgBytes, err := os.ReadFile(configPath)
	if err != nil {
		return err
	}
	var topOrder []string
	var doc yamlv3.Node
	if err := yamlv3.Unmarshal(cfgBytes, &doc); err == nil && len(doc.Content) > 0 {
		root := doc.Content[0]
		if root.Kind == yamlv3.MappingNode {
			for i := 0; i+1 < len(root.Content); i += 2 {
				topOrder = append(topOrder, root.Content[i].Value)
			}
		}
	}
	var cfg map[string]any
	if err := yaml.Unmarshal(cfgBytes, &cfg); err != nil || cfg == nil {
		return errors.New("invalid config yaml")
	}

	proxies := mapItems(cfg["proxies"])
	groups := mapItems(cfg["proxy-groups"])
	proxies = patchNodesSlices(proxies, groups, nodes)

	outProxies := make([]any, 0, len(proxies))
	for _, p := range proxies {
		outProxies = append(outProxies, p)
	}
	cfg["proxies"] = outProxies

	outGroups := make([]any, 0, len(groups))
	for _, g := range groups {
		outGroups = append(outGroups, g)
	}
	cfg["proxy-groups"] = outGroups

	outBytes, err := marshalYamlNode(orderedYamlNode(cfg, topOrder))
	if err != nil {
		return err
	}
	return os.WriteFile(outPath, outBytes, 0600)
}

func nodeGroupName(group map[string]any) (string, bool) {
	name, ok := group["name"].(string)
	return name, ok && name != ""
}

func nodeIncludesAllProxies(group map[string]any) bool {
	if value, ok := group["include-all"].(bool); ok && value {
		return true
	}
	value, ok := group["include-all-proxies"].(bool)
	return ok && value
}

func nodeCombineExcludeFilter(target map[string]any, filter string) {
	if existing, ok := target["exclude-filter"].(string); ok && existing != "" {
		target["exclude-filter"] = existing + "|" + filter
		return
	}
	target["exclude-filter"] = filter
}

func uniqueLibraryNodeName(name string, used map[string]bool) string {
	candidate := name
	for index := 2; used[candidate]; index++ {
		candidate = name + " " + strconv.Itoa(index)
	}
	used[candidate] = true
	return candidate
}

// PrependScriptNodesFile prepends library nodes (marked with x-node) before an external override script runs.
// Preserves JSON format when the input file is JSON so bettbox-forge pipelines continue unchanged.
func PrependScriptNodesFile(configPath, nodesPath, outPath string) error {
	nodesData, err := os.ReadFile(nodesPath)
	if err != nil {
		return err
	}
	var nodes []PatchNode
	if err := json.Unmarshal(nodesData, &nodes); err != nil {
		return err
	}
	cfgBytes, err := os.ReadFile(configPath)
	if err != nil {
		return err
	}
	var cfg map[string]any
	isJSON := json.Unmarshal(cfgBytes, &cfg) == nil && cfg != nil
	if !isJSON {
		if err := yaml.Unmarshal(cfgBytes, &cfg); err != nil || cfg == nil {
			return errors.New("invalid config")
		}
	}
	proxies := mapItems(cfg["proxies"])
	groups := mapItems(cfg["proxy-groups"])
	used := make(map[string]bool, len(proxies)+len(groups)+len(nodeProtectedProxyNames)+len(nodes)+1)
	for _, name := range nodeProtectedProxyNames {
		used[name] = true
	}
	used["GLOBAL"] = true
	for _, proxy := range proxies {
		if name, ok := proxy["name"].(string); ok {
			used[name] = true
		}
	}
	for _, group := range groups {
		if name, ok := nodeGroupName(group); ok {
			used[name] = true
		}
	}
	prepended := make([]any, 0, len(nodes)+len(proxies))
	for _, node := range nodes {
		name, _ := node.Proxy["name"].(string)
		if name == "" {
			continue
		}
		proxy := maps.Clone(node.Proxy)
		delete(proxy, "dialer-proxy")
		proxy["name"] = uniqueLibraryNodeName(name, used)
		proxy[nodeMarker] = name
		prepended = append(prepended, proxy)
	}
	for _, proxy := range proxies {
		prepended = append(prepended, proxy)
	}
	cfg["proxies"] = prepended
	if isJSON {
		outBytes, err := json.Marshal(cfg)
		if err != nil {
			return err
		}
		return os.WriteFile(outPath, outBytes, 0600)
	}
	outBytes, err := marshalYamlNode(orderedYamlNode(cfg, nil))
	if err != nil {
		return err
	}
	return os.WriteFile(outPath, outBytes, 0600)
}

func stripMarkers(proxies []map[string]any, groups []map[string]any) {
	for _, group := range groups {
		delete(group, regionMarker)
		delete(group, regionNodesMarker)
	}
	for _, proxy := range proxies {
		delete(proxy, nodeMarker)
	}
}

func nodeGroupMembers(group map[string]any) []string {
	items, _ := group["proxies"].([]any)
	members := make([]string, 0, len(items))
	for _, item := range items {
		if name, ok := item.(string); ok {
			members = append(members, name)
		}
	}
	return members
}

func dialerReach(dialer string, groups map[string]map[string]any, dialers map[string]string) map[string]bool {
	reached := map[string]bool{}
	queue := []string{dialer}
	visit := func(name string) {
		if name != "" && !reached[name] {
			reached[name] = true
			queue = append(queue, name)
		}
	}
	reached[dialer] = true
	for len(queue) > 0 {
		name := queue[0]
		queue = queue[1:]
		group, isGroup := groups[name]
		if !isGroup {
			visit(dialers[name])
			continue
		}
		for _, member := range nodeGroupMembers(group) {
			visit(member)
		}
		if nodeIncludesAllProxies(group) {
			for _, target := range dialers {
				visit(target)
			}
		}
	}
	return reached
}

func groupHasMember(group map[string]any, names ...string) bool {
	for _, member := range nodeGroupMembers(group) {
		for _, name := range names {
			if member == name {
				return true
			}
		}
	}
	return false
}

func leadingMembersEnd(members []any, groups map[string]map[string]any, isNode map[string]bool) int {
	for index, member := range members {
		name, _ := member.(string)
		if _, ok := groups[name]; !ok && !isNode[name] && !slices.Contains(nodeProtectedProxyNames, name) {
			return index
		}
	}
	return len(members)
}

func matchesGroupFilter(group map[string]any, name string) bool {
	filter, _ := group["filter"].(string)
	if filter == "" {
		return true
	}
	for _, part := range strings.Split(filter, "`") {
		reg, err := utils.CompileRegexp(part, regexp2.None)
		if err != nil {
			continue
		}
		if ok, _ := reg.MatchString(name); ok {
			return true
		}
	}
	return false
}

func isSelectGroup(group map[string]any) bool {
	kind, _ := group["type"].(string)
	return strings.EqualFold(kind, "select")
}

func patchNodesSlices(proxies []map[string]any, groupList []map[string]any, nodes []PatchNode) []map[string]any {
	defer func() { stripMarkers(proxies, groupList) }()
	if len(nodes) == 0 {
		return proxies
	}
	used := make(map[string]bool, len(proxies)+len(groupList)+len(nodeProtectedProxyNames)+len(nodes))
	for _, name := range nodeProtectedProxyNames {
		used[name] = true
	}
	used["GLOBAL"] = true
	dialers := map[string]string{}
	proxyNames := make(map[string]bool, len(proxies)+len(nodes))
	marked := map[string][]map[string]any{}
	for _, proxy := range proxies {
		name, ok := proxy["name"].(string)
		if !ok {
			continue
		}
		used[name] = true
		proxyNames[name] = true
		if original, ok := proxy[nodeMarker].(string); ok {
			marked[original] = append(marked[original], proxy)
		}
		if dialer, ok := proxy["dialer-proxy"].(string); ok && dialer != "" {
			dialers[name] = dialer
		}
	}
	groups := make(map[string]map[string]any, len(groupList))
	regionOf := map[string]string{}
	regionGroups := map[string][]string{}
	nodeRegions := map[string][]string{}
	for _, group := range groupList {
		name, ok := nodeGroupName(group)
		if !ok {
			continue
		}
		used[name] = true
		groups[name] = group
		region, _ := group[regionMarker].(string)
		if region == "" {
			continue
		}
		regionOf[name] = region
		regionGroups[region] = append(regionGroups[region], name)
		if !isSelectGroup(group) {
			continue
		}
		members, _ := group[regionNodesMarker].([]any)
		for _, member := range members {
			if node, ok := member.(string); ok {
				nodeRegions[node] = append(nodeRegions[node], name)
			}
		}
	}
	names := make([]string, len(nodes))
	existing := make([]map[string]any, len(nodes))
	renamed := make(map[string]string, len(nodes))
	for index, node := range nodes {
		name, _ := node.Proxy["name"].(string)
		if name == "" {
			continue
		}
		if node.Scripted {
			candidates := marked[name]
			if len(candidates) == 0 {
				continue
			}
			existing[index] = candidates[0]
			marked[name] = candidates[1:]
			names[index], _ = existing[index]["name"].(string)
		} else {
			names[index] = uniqueLibraryNodeName(name, used)
		}
		if _, ok := renamed[name]; !ok {
			renamed[name] = names[index]
		}
	}
	isNode := make(map[string]bool, len(nodes))
	for _, name := range names {
		if name != "" {
			isNode[name] = true
		}
	}
	for index, node := range nodes {
		name := names[index]
		if name == "" {
			continue
		}
		original, _ := node.Proxy["name"].(string)
		proxy := existing[index]
		scripted := proxy != nil
		if !scripted {
			proxy = maps.Clone(node.Proxy)
			proxy["name"] = name
			delete(proxy, "dialer-proxy")
		}
		dialer := ""
		if node.Dialer != "" {
			_, isGroup := groups[node.Dialer]
			switch {
			case isGroup || proxyNames[node.Dialer]:
				dialer = node.Dialer
			case isNode[renamed[node.Dialer]]:
				dialer = renamed[node.Dialer]
			}
		}
		var blocked map[string]bool
		if dialer != "" {
			blocked = dialerReach(dialer, groups, dialers)
			if blocked[name] {
				dialer = ""
				blocked = nil
			}
		}
		if dialer != "" {
			proxy["dialer-proxy"] = dialer
			dialers[name] = dialer
		}
		targets := map[string]bool{}
		for _, target := range node.Groups {
			if _, ok := groups[target]; ok && !blocked[target] {
				targets[target] = true
			}
		}
		if node.Beside != "" {
			for current, candidate := range groups {
				if blocked[current] || !isSelectGroup(candidate) {
					continue
				}
				if groupHasMember(candidate, node.Beside) && !groupHasMember(candidate, "REJECT", "REJECT-DROP") {
					targets[current] = true
				}
			}
		}
		if node.Regions {
			for _, current := range nodeRegions[original] {
				if !blocked[current] {
					targets[current] = true
				}
			}
		}
		if !node.Landing {
			for current := range targets {
				region := regionOf[current]
				if region == "" || !isSelectGroup(groups[current]) {
					continue
				}
				for _, peer := range regionGroups[region] {
					if !blocked[peer] {
						targets[peer] = true
					}
				}
			}
		}
		exclude := "^" + regexp.QuoteMeta(name) + "$"
		for _, group := range groupList {
			current, ok := nodeGroupName(group)
			if !ok {
				continue
			}
			includeAll := nodeIncludesAllProxies(group)
			switch {
			case scripted && (includeAll || groupHasMember(group, name)):
			case targets[current] && !includeAll:
				members, _ := group["proxies"].([]any)
				pos := len(members)
				if isSelectGroup(group) {
					pos = leadingMembersEnd(members, groups, isNode)
				}
				group["proxies"] = slices.Insert(members, pos, any(name))
			case targets[current] && isSelectGroup(group) && matchesGroupFilter(group, name):
				members, _ := group["proxies"].([]any)
				group["proxies"] = slices.Insert(members, leadingMembersEnd(members, groups, isNode), any(name))
			case !targets[current] && includeAll:
				nodeCombineExcludeFilter(group, exclude)
			}
		}
		proxyNames[name] = true
		if !scripted {
			proxies = append(proxies, proxy)
		}
	}
	return proxies
}
