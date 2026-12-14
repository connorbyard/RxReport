package main

import "core:bufio"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/xml"
import "core:fmt"
import "core:os"
import "core:strings"

// DATA
// ----------------------------------------------------------------

@(rodata)
EDIT_OPERATIONS := [?]string {
    "Clip Gain: Drag Curve",
    "Clip Gain: Add Node",
    "Clip Gain: Move Node",
    "Clip Gain: Remove Selection",
}

Report_State :: struct {
    output:        ^strings.Builder,
    summary:       bool,
    steps:         int,
    editing_steps: int,
}

// INPUT
// ----------------------------------------------------------------

prompt :: proc(scanner: ^bufio.Scanner, label: string, optional := false) -> string {
    for {
        fmt.print(label)

        if !bufio.scanner_scan(scanner) {
            fmt.eprintln("Input cancelled or unavailable")
            os.exit(1)
        }

        text := strings.trim_space(bufio.scanner_text(scanner))

        if text != "" || optional {
            return strings.clone(text)
        }

        fmt.println("Input cannot be empty.")
    }
}

// FILE OPERATIONS
// ----------------------------------------------------------------

read_file :: proc(path: string) -> []u8 {
    data, err := os.read_entire_file(path, context.allocator)

    if err != nil {
        fmt.eprintln("Failed to read file:", path, err)
        os.exit(1)
    }

    return data
}

file_size :: proc(path: string) -> i64 {
    file, err := os.open(path)

    if err != nil {
        fmt.eprintln("Failed to open file:", path, err)
        os.exit(1)
    }
    defer os.close(file)

    size, size_err := os.file_size(file)

    if size_err != nil {
        fmt.eprintln("Failed to determine file size:", path, size_err)
        os.exit(1)
    }

    return size
}

hex_digest :: proc(digest: []u8) -> string {
    encoded, err := hex.encode(digest)

    if err != .None {
        fmt.eprintln("Failed to encode hash:", err)
        os.exit(1)
    }

    return string(encoded)
}

file_hash :: proc(path: string, algorithm: hash.Algorithm) -> string {
    digest, err := hash.hash_file_by_name(algorithm, path)

    if err != nil {
        fmt.eprintln("Failed to hash file:", path, err)
        os.exit(1)
    }
    defer delete(digest)

    return hex_digest(digest)
}

data_hash :: proc(data: []u8, algorithm: hash.Algorithm) -> string {
    digest := hash.hash_bytes(algorithm, data)
    defer delete(digest)

    return hex_digest(digest)
}

write_report :: proc(path: string, text: string) {
    file, err := os.open(path, {.Write, .Create, .Excl})

    if err != nil {
        fmt.eprintln("Failed to create output file:", err)
        os.exit(1)
    }

    written, write_err := os.write_string(file, text)
    close_err := os.close(file)

    if write_err != nil || close_err != nil || written != len(text) {
        fmt.eprintln("Failed to write complete report:", write_err, close_err)
        fmt.eprintln("The output file may be incomplete.")
        os.exit(1)
    }
}

// LOGIC
// ----------------------------------------------------------------

indent :: proc(output: ^strings.Builder, depth: int) {
    for _ in 0..<depth {
        strings.write_string(output, "    ")
    }
}

element_text :: proc(elem: xml.Element) -> (string, bool) {
    if len(elem.value) != 1 do return "", false
    if len(elem.attribs) != 0 do return "", false

    text, ok := elem.value[0].(string)

    return text, ok
}

child_text :: proc(doc: ^xml.Document, parent: xml.Element_ID, name: string) -> string {
    id, found := xml.find_child_by_ident(doc, parent, name)

    if !found do return ""

    text, _ := element_text(doc.elements[id])

    return text
}

edit_index :: proc(doc: ^xml.Document, id: xml.Element_ID) -> int {
    if doc.elements[id].ident != "Render" do return -1

    name := child_text(doc, id, "OperationName")

    for operation, i in EDIT_OPERATIONS {
        if name == operation do return i
    }

    return -1
}

// REPORT
// ----------------------------------------------------------------

print_media :: proc(output: ^strings.Builder, title, path: string) {
    fmt.sbprintln(output, title)
    fmt.sbprintln(output, "------------------------------------------------------------")

    if path == "" {
        fmt.sbprintln(output, "Not provided.")
        fmt.sbprintln(output)
        return
    }

    size   := file_size(path)
    md5    := file_hash(path, .Insecure_MD5)
    sha256 := file_hash(path, .SHA256)

    defer delete(md5)
    defer delete(sha256)

    fmt.sbprintf(output, "Path:   %s\n", path)
    fmt.sbprintf(output, "Size:   %d bytes\n", size)
    fmt.sbprintf(output, "MD5:    %s\n", md5)
    fmt.sbprintf(output, "SHA256: %s\n", sha256)
    fmt.sbprintln(output)
}

print_edit_group :: proc(doc: ^xml.Document, elem: xml.Element, start, depth: int, state: ^Report_State) -> int {
    counts: [len(EDIT_OPERATIONS)]int

    first_timestamp: string
    last_timestamp:  string

    output := state.output
    end := start

    // Consume consecutive editing operations.

    for end < len(elem.value) {
        id, ok := elem.value[end].(xml.Element_ID)

        if !ok do break

        index := edit_index(doc, id)

        if index < 0 do break

        timestamp := child_text(doc, id, "TimeStamp")

        if end == start {
            first_timestamp = timestamp
        }

        last_timestamp = timestamp

        counts[index] += 1
        end += 1
    }

    count := end - start

    if count == 0 do return start

    // Editing block heading.

    fmt.sbprintln(output)
    indent(output, depth)

    fmt.sbprintf(
        output,
        "STEPS %d-%d: Clip Gain Editing\n",
        state.steps + 1,
        state.steps + count,
    )

    // Editing timestamps.

    if first_timestamp == "" do first_timestamp = "(not recorded)"
    if last_timestamp == "" do last_timestamp = "(not recorded)"

    indent(output, depth + 1)
    fmt.sbprintf(output, "First: %s\n", first_timestamp)

    indent(output, depth + 1)
    fmt.sbprintf(output, "Last:  %s\n", last_timestamp)

    // Editing counts.

    for name, i in EDIT_OPERATIONS {
        if counts[i] == 0 do continue

        indent(output, depth + 1)
        fmt.sbprintf(output, "%-27s %d\n", name, counts[i])
    }

    indent(output, depth + 1)
    fmt.sbprintf(output, "Total: %d\n", count)

    state.steps += count
    state.editing_steps += count

    return end
}

print_element :: proc(doc: ^xml.Document, id: xml.Element_ID, depth: int, state: ^Report_State) {
    elem := doc.elements[id]
    output := state.output

    // Element heading.

    if elem.ident == "Render" {
        state.steps += 1

        if edit_index(doc, id) >= 0 {
            state.editing_steps += 1
        }

        name := child_text(doc, id, "OperationName")

        if name == "" do name = child_text(doc, id, "Description")
        if name == "" do name = "Unknown Operation"

        fmt.sbprintln(output)
        indent(output, depth)
        fmt.sbprintf(output, "STEP %d: %s\n", state.steps, name)

    } else {
        indent(output, depth)

        if text, ok := element_text(elem); ok {
            fmt.sbprintf(output, "%s: %s\n", elem.ident, text)
            return
        }

        if len(elem.value) == 0 && len(elem.attribs) == 0 {
            fmt.sbprintf(output, "%s: (empty)\n", elem.ident)
            return
        }

        fmt.sbprintf(output, "%s:\n", elem.ident)
    }

    // Element attributes.

    for attr in elem.attribs {
        indent(output, depth + 1)
        fmt.sbprintf(output, "@%s: %s\n", attr.key, attr.val)
    }

    // Element contents.

    for i := 0; i < len(elem.value); i += 1 {
        value := elem.value[i]

        switch v in value {
        case string:
            indent(output, depth + 1)
            fmt.sbprintln(output, v)

        case xml.Element_ID:
            child := doc.elements[v]

            // Summarise consecutive editing operations.

            if state.summary && child.ident == "Render" {
                next := print_edit_group(doc, elem, i, depth + 1, state)

                if next > i {
                    i = next - 1
                    continue
                }
            }

            // Combine recognised parameter pairs.

            if elem.ident == "Render" && child.ident == "Key" && i + 1 < len(elem.value) {
                key, key_ok := element_text(child)
                next_id, next_ok := elem.value[i + 1].(xml.Element_ID)

                if key_ok && next_ok {
                    next := doc.elements[next_id]
                    text, text_ok := element_text(next)

                    if text_ok {
                        switch next.ident {
                        case "Number", "Enum", "Bool", "Str":
                            indent(output, depth + 1)
                            fmt.sbprintf(output, "%s = %s [%s]\n", key, text, next.ident)

                            i += 1
                            continue
                        }
                    }
                }
            }

            // Generic traversal.

            print_element(doc, v, depth + 1, state)
        }
    }
}

print_report :: proc(doc: ^xml.Document, output: ^strings.Builder, summary: bool) {
    state := Report_State{
        output  = output,
        summary = summary,
    }

    if summary {
        fmt.sbprintln(output, "SUMMARY HISTORY")
        fmt.sbprintln(output, "===============")
        fmt.sbprintln(output)
        fmt.sbprintln(output, "Consecutive recognised editing actions are grouped.")
        fmt.sbprintln(output, "Individual editing timestamps and regions appear in the full history.")
    } else {
        fmt.sbprintln(output, "COMPLETE HISTORY")
        fmt.sbprintln(output, "================")
    }

    fmt.sbprintln(output)

    print_element(doc, 0, 0, &state)

    fmt.sbprintln(output)
    fmt.sbprintln(output, "Report Summary")
    fmt.sbprintln(output, "--------------")
    fmt.sbprintf(output, "Total Operations: %d\n", state.steps)
    fmt.sbprintf(output, "Processing Steps: %d\n", state.steps - state.editing_steps)
    fmt.sbprintf(output, "Editing Steps:    %d\n", state.editing_steps)
}

// RUNTIME
// ----------------------------------------------------------------

main :: proc() {
    fmt.println("RX REPORT")
    fmt.println("=========")
    fmt.println()

    // INPUT
    // ------------------------------------------------------------

    scanner: bufio.Scanner
    bufio.scanner_init(&scanner, os.to_stream(os.stdin))
    defer bufio.scanner_destroy(&scanner)

    project_name   := prompt(&scanner, "Project name:                  ")
    generated_by   := prompt(&scanner, "Generated by:                  ")
    source_path    := prompt(&scanner, "Source media path:             ")
    processed_path := prompt(&scanner, "Processed media path (optional): ", true)
    xml_path       := prompt(&scanner, "XML path:                      ")
    output_path    := prompt(&scanner, "Output path:                   ")

    defer delete(project_name)
    defer delete(generated_by)
    defer delete(source_path)
    defer delete(processed_path)
    defer delete(xml_path)
    defer delete(output_path)

    // LOAD
    // ------------------------------------------------------------

    fmt.println("\nLoading XML...")

    xml_data := read_file(xml_path)
    defer delete(xml_data)

    // Hash the exact data being supplied to the XML parser.

    md5_before    := data_hash(xml_data, .Insecure_MD5)
    sha256_before := data_hash(xml_data, .SHA256)

    defer delete(md5_before)
    defer delete(sha256_before)

    doc, err := xml.parse_string(string(xml_data), path = xml_path)

    if err != .None {
        fmt.eprintln("Failed to parse XML:", err)
        os.exit(1)
    }
    defer xml.destroy(doc)

    if len(doc.elements) == 0 {
        fmt.eprintln("XML document is empty")
        os.exit(1)
    }

    if doc.elements[0].ident != "RXHistory" {
        fmt.eprintln("Input is not an RX History document.")
        os.exit(1)
    }

    // GENERATE
    // ------------------------------------------------------------

    report := strings.builder_make()
    defer strings.builder_destroy(&report)

    fmt.sbprintln(&report, "RX REPORT")
    fmt.sbprintln(&report, "=========")
    fmt.sbprintln(&report)

    fmt.sbprintf(&report, "Project:      %s\n", project_name)
    fmt.sbprintf(&report, "Generated by: %s\n", generated_by)
    fmt.sbprintln(&report)

    // Media information.

    fmt.println("Hashing source media...")
    print_media(&report, "SOURCE MEDIA", source_path)

    if processed_path != "" {
        fmt.println("Hashing processed media...")
    }

    print_media(&report, "PROCESSED MEDIA", processed_path)

    // XML information.

    fmt.sbprintln(&report, "RX HISTORY XML")
    fmt.sbprintln(&report, "------------------------------------------------------------")
    fmt.sbprintf(&report, "Path:   %s\n", xml_path)
    fmt.sbprintf(&report, "Size:   %d bytes\n", len(xml_data))
    fmt.sbprintf(&report, "MD5:    %s\n", md5_before)
    fmt.sbprintf(&report, "SHA256: %s\n", sha256_before)
    fmt.sbprintln(&report)

    // Processing histories.

    fmt.println("Generating report...")

    print_report(doc, &report, true)

    fmt.sbprintln(&report)
    fmt.sbprintln(&report, "============================================================")
    fmt.sbprintln(&report)

    print_report(doc, &report, false)

    // VERIFY
    // ------------------------------------------------------------

    fmt.println("Verifying XML integrity...")

    xml_after := read_file(xml_path)
    defer delete(xml_after)

    md5_after    := data_hash(xml_after, .Insecure_MD5)
    sha256_after := data_hash(xml_after, .SHA256)

    defer delete(md5_after)
    defer delete(sha256_after)

    integrity_ok := md5_before == md5_after &&
                    sha256_before == sha256_after &&
                    len(xml_data) == len(xml_after)

    if !integrity_ok {
        fmt.eprintln("XML integrity verification failed.")
        fmt.eprintln("The XML contents changed during report generation.")
        fmt.eprintln("Report has not been exported.")
        os.exit(1)
    }

    fmt.sbprintln(&report)
    fmt.sbprintln(&report, "XML INTEGRITY VERIFICATION")
    fmt.sbprintln(&report, "==========================")
    fmt.sbprintln(&report)

    fmt.sbprintf(&report, "MD5 Before:    %s\n", md5_before)
    fmt.sbprintf(&report, "MD5 After:     %s\n", md5_after)
    fmt.sbprintln(&report)

    fmt.sbprintf(&report, "SHA256 Before: %s\n", sha256_before)
    fmt.sbprintf(&report, "SHA256 After:  %s\n", sha256_after)
    fmt.sbprintln(&report)

    fmt.sbprintln(&report, "Integrity: MATCH")
    fmt.sbprintln(&report, "XML contents match at both verification points.")

    fmt.println("XML integrity verified.")

    // EXPORT
    // ------------------------------------------------------------

    fmt.println("Writing report...")

    write_report(output_path, strings.to_string(report))

    fmt.println("\nReport successfully exported to", output_path)
}
