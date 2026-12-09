import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import Common
import SocialClientCore

struct ComposerView: View {
	@Environment(AppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State private var photo: PhotosPickerItem?
	@State private var files = false
	@State private var preparing = false
	@State private var preview: UIImage?

	var body: some View {
		@Bindable var model = model
		NavigationStack {
			Form {
				Section {
					image
				}
				Section {
					TextEditor(text: $model.draft.caption).frame(minHeight: 100)
						.disabled(model.draft.submitted != nil || model.busy)
				} header: {
					Text("Caption (optional)")
				} footer: {
					Text("\(model.draft.caption.count) / \(Limits.caption)").font(.caption)
						.foregroundStyle(model.draft.caption.count > Limits.caption ? .red : .secondary)
				}
			}
			.navigationTitle("New post")
			.toolbar {
				saveAndClose
				publish
			}
			.interactiveDismissDisabled(model.busy)
			.onChange(of: model.draft.caption) { _, _ in model.saveDraft() }
			.onChange(of: photo) { _, value in
				Task {
					preparing = true
					defer { preparing = false }
					do {
						if let data = try await value?.loadTransferable(type: Data.self) {
							try await prepare(data)
						}
					} catch {
						model.errorLog.record(error, during: "Prepare photo from Photos")
					}
				}
			}
			.fileImporter(isPresented: $files, allowedContentTypes: [.image]) { result in
				Task {
					preparing = true
					defer { preparing = false }
					do {
						let url = try result.get()
						let access = url.startAccessingSecurityScopedResource()
						defer {
							if access {
								url.stopAccessingSecurityScopedResource()
							}
						}
						let data =
							try await Task.detached { () throws -> Data in
								let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
								guard size <= 256 * 1_024 * 1_024 else {
									throw APIError("image_too_large", "Choose an image smaller than 256 MiB.")
								}
								return try Data(contentsOf: url)
							}
							.value
						try await prepare(data)
					} catch {
						model.errorLog.record(error, during: "Prepare photo from Files")
					}
				}
			}
			.task { await loadPreview() }
		}
	}

	@ViewBuilder
	private var image: some View {
		if let preview {
			Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 320)
				.frame(maxWidth: .infinity)
		} else {
			ContentUnavailableView("Choose one image", systemImage: "photo")
		}
		HStack {
			PhotosPicker(selection: $photo, matching: .images, photoLibrary: .shared()) {
				Label("Photos", systemImage: "photo")
			}
			Spacer()
			Button("Files", systemImage: "folder") { files = true }
		}
		.disabled(preparing || model.busy || model.draft.submitted != nil)
		if preparing {
			ProgressView("Preparing image…")
		}
	}

	private var saveAndClose: some View {
		Button("Save & close") {
			model.saveDraft()
			dismiss()
		}
		.disabled(model.busy)
	}

	private var publish: some View {
		Button(
			model.busy ? "Publishing…" : model.draft.submitted == nil ? "Publish post" : "Retry publication"
		) {
			Task {
				if await model.publish() {
					dismiss()
				}
			}
		}
		.disabled(
			preparing || model.busy || model.draft.jpeg == nil || model.draft.caption.count > Limits.caption
		)
	}

	private func prepare(_ data: Data) async throws {
		guard let namespace = model.namespace, !model.removingAccount else { return }
		let jpeg = try await Task.detached(priority: .userInitiated) { try MediaPreparation.jpeg(from: data) }.value
		guard model.namespace == namespace, !model.removingAccount else { return }
		model.draft.jpeg = jpeg
		model.draft.upload = nil
		model.draft.submitted = nil
		model.saveDraft()
		await loadPreview()
	}

	private func loadPreview() async {
		guard let data = model.draft.jpeg else { return }
		let image = await Task.detached { MediaPreparation.downsample(data, edge: 800) }.value
		if let image {
			preview = UIImage(cgImage: image)
		} else {
			model.errorLog.record("Could not decode the draft image.", during: "Load draft preview")
		}
	}
}
