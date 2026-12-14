# Download only pinned archives. Refuse to extract a partial or changed file.
fetch() {
    local archive=$1 url=$2 digest=$3
    if [[ ! -f $archive ]]; then
        curl --fail --location --retry 3 "$url" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 --check
}
