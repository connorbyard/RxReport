package main

import "core:bufio"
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

// LOGIC
// ----------------------------------------------------------------

prompt :: proc(scanner: ^bufio.Scanner, label: string) -> string {
    for {
        fmt.print(label)

        if !bufio.scanner_scan(scanner) {
            fmt.eprintln("Input cancelled or unavailable")
            os.exit(1)
        }

        text := strings.trim_space(bufio.scanner_text(scanner))

        if text != "" {
            return strings.clone(text)
        }

        fmt.println("Input cannot be empty.")
    }
}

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

    project_name := prompt(&scanner, "Project name: ")
    generated_by := prompt(&scanner, "Generated by: ")
    xml_path     := prompt(&scanner, "XML path:     ")
    output_path  := prompt(&scanner, "Output path:  ")

    defer delete(project_name)
    defer delete(generated_by)
    defer delete(xml_path)
    defer delete(output_path)

fmt.println()

    // LOAD
    // ------------------------------------------------------------

    fmt.println("\nLoading XML...")

    doc, err := xml.load_from_file(xml_path)

    if err != .None {
        fmt.eprintln("Failed to load XML:", err)
        os.exit(1)
    }
    defer xml.destroy(doc)

    if len(doc.elements) == 0 {
        fmt.eprintln("XML document is empty")
        os.exit(1)
    }

    // GENERATE
    // ------------------------------------------------------------

    fmt.println("Generating report...")

    report := strings.builder_make()
    defer strings.builder_destroy(&report)

    fmt.sbprintln(&report, "RX REPORT")
    fmt.sbprintln(&report, "=========")
    fmt.sbprintln(&report)

    fmt.sbprintf(&report, "Project:      %s\n", project_name)
    fmt.sbprintf(&report, "Generated by: %s\n", generated_by)
    fmt.sbprintf(&report, "History XML:  %s\n", xml_path)

    fmt.sbprintln(&report)

    print_report(doc, &report, true)

    fmt.sbprintln(&report)
    fmt.sbprintln(&report, "============================================================")
    fmt.sbprintln(&report)

    print_report(doc, &report, false)

    // EXPORT
    // ------------------------------------------------------------

    fmt.println("Writing report...")

    file, file_err := os.open(output_path, {.Write, .Create, .Excl})

    if file_err != nil {
        fmt.eprintln("Failed to create output file:", file_err)
        os.exit(1)
    }

    text := strings.to_string(report)

    written, write_err := os.write_string(file, text)
    close_err := os.close(file)

    if write_err != nil || close_err != nil || written != len(text) {
        fmt.eprintln("Failed to write complete report:", write_err, close_err)
        fmt.eprintln("The output file may be incomplete.")
        os.exit(1)
    }

    fmt.println("\nReport successfully exported to", output_path)
}
