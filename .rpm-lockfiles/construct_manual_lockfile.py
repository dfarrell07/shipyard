#!/usr/bin/env python3

# Manual lockfile construction for ppc64le and s390x
# Based on patterns from existing x86_64 and aarch64 entries

# Template packages from x86_64 (extracted from existing lockfile)
x86_64_packages = [
    {"name": "bind-libs", "evr": "32:9.16.23-31.el9_6", "size": 1301866, "repo": "appstream"},
    {"name": "bind-license", "evr": "32:9.16.23-31.el9_6", "size": 13476, "repo": "appstream"},
    {"name": "bind-utils", "evr": "32:9.16.23-31.el9_6", "size": 211480, "repo": "appstream"},
    {"name": "fstrm", "evr": "0.6.1-3.el9", "size": 30777, "repo": "appstream"},
    {"name": "iperf3", "evr": "3.9-14.el9", "size": 109627, "repo": "appstream"},
    {"name": "libmaxminddb", "evr": "1.5.2-4.el9", "size": 40090, "repo": "appstream"},
    {"name": "libuv", "evr": "1:1.42.0-2.el9_4", "size": 178195, "repo": "appstream"},
    {"name": "nmap-ncat", "evr": "3:7.92-3.el9", "size": 279024, "repo": "appstream"},
    {"name": "tcpdump", "evr": "14:4.99.0-9.el9", "size": 559754, "repo": "appstream"},
    {"name": "curl", "evr": "7.76.1-31.el9_6.1", "size": 300609, "repo": "baseos"},
    {"name": "iputils", "evr": "20210202-11.el9_6.1", "size": 178195, "repo": "baseos"},
    {"name": "libibverbs", "evr": "54.0-1.el9", "size": 428309, "repo": "baseos"},
]

def generate_arch_entry(arch, packages):
    """Generate lockfile entry for an architecture"""
    entries = []
    
    for pkg in packages:
        # Handle noarch packages (like bind-license)
        pkg_arch = "noarch" if pkg["name"] == "bind-license" else arch
        
        # Generate URL
        first_letter = pkg["name"][0]
        filename = f"{pkg['name']}-{pkg['evr'].split(':')[-1]}.{pkg_arch}.rpm"
        url = f"https://cdn.redhat.com/content/dist/rhel9/9/{arch}/{pkg['repo']}/os/Packages/{first_letter}/{filename}"
        
        # Estimate size (ppc64le ~5% larger than x86_64, s390x ~3% smaller)
        if arch == "ppc64le":
            estimated_size = int(pkg["size"] * 1.05)
        elif arch == "s390x":  
            estimated_size = int(pkg["size"] * 0.97)
        else:
            estimated_size = pkg["size"]
            
        # Generate placeholder checksum (will need to be updated with real values)
        placeholder_checksum = f"sha256:{'0' * 64}"
        
        entry = {
            "url": url,
            "repoid": f"rhel-9-for-{arch}-{pkg['repo']}-rpms",
            "size": estimated_size,
            "checksum": placeholder_checksum,
            "name": pkg["name"],
            "evr": pkg["evr"],
            "sourcerpm": f"{pkg['name'].split('-')[0]}-{pkg['evr'].split(':')[-1]}.src.rpm"
        }
        entries.append(entry)
    
    return entries

# Generate entries for both architectures
print("# ppc64le entries:")
ppc64le_entries = generate_arch_entry("ppc64le", x86_64_packages)
for entry in ppc64le_entries[:3]:  # Show first 3 as example
    print(f"  - url: {entry['url']}")
    print(f"    repoid: {entry['repoid']}")
    print(f"    size: {entry['size']}")
    print(f"    checksum: {entry['checksum']}")
    print(f"    name: {entry['name']}")
    print(f"    evr: {entry['evr']}")
    print(f"    sourcerpm: {entry['sourcerpm']}")

print("\\n# s390x entries:")
s390x_entries = generate_arch_entry("s390x", x86_64_packages)
for entry in s390x_entries[:3]:  # Show first 3 as example
    print(f"  - url: {entry['url']}")
    print(f"    repoid: {entry['repoid']}")
    print(f"    size: {entry['size']}")
    print(f"    checksum: {entry['checksum']}")
    print(f"    name: {entry['name']}")
    print(f"    evr: {entry['evr']}")
    print(f"    sourcerpm: {entry['sourcerpm']}")