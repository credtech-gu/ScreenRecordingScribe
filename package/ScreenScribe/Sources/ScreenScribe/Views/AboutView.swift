import SwiftUI

struct AboutView: View {
    private let jordanHendersonDOI = URL(string: "https://doi.org/10.1207/s15327809jls0401_2")
    private let mondadaDOI = URL(string: "https://doi.org/10.1080/08351813.2018.1413878")

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(AboutContent.name)
                        .font(.title2.weight(.semibold))
                    Text(AboutContent.summary)
                        .textSelection(.enabled)

                    Text(AboutContent.developmentStatement)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .tint(.accentColor)
                        .pointingHandOnHover()
                        .padding(.top, 2)
                }
                .padding(.vertical, 4)
            }

            Section("Transcript conventions") {
                convention(
                    "Jordan/Henderson — a timed parallel transcript of talk and visible activity.",
                    citation: "Jordan, B., & Henderson, A. (1995). Interaction analysis: Foundations and practice. Journal of the Learning Sciences, 4(1), 39–103.",
                    url: jordanHendersonDOI
                )
                convention(
                    "Jefferson/Mondada — a fixed-column conversation-analysis layout with pauses and screen tiers.",
                    citation: "Mondada, L. (2018). Multiple temporalities of language and body in interaction: Challenges for transcribing multimodality. Research on Language and Social Interaction, 51(1), 85–106.",
                    url: mondadaDOI
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("About")
    }

    private func convention(_ text: String, citation: String, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .textSelection(.enabled)
            if let url {
                HoverLink(title: citation, destination: url)
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(citation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}
